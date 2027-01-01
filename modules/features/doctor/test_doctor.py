import contextlib
import io
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import doctor

NOW = 1_800_000_000
DAY = doctor.DAY
OLD, NEW = "a" * 40, "b" * 40
GIB = 2**30


def levels(findings):
    return [one["level"] for one in findings]


class Version(unittest.TestCase):
    def judge(self, revision, newest=NEW, distance=None):
        return doctor.judge_version(revision, newest, distance, "switch")

    def test_newest_commit_is_fine(self):
        self.assertEqual(self.judge(NEW), [])

    def test_behind(self):
        [one] = self.judge(OLD, distance=(206, 0))
        self.assertEqual((one["level"], one["text"]), ("warning", "206 commits behind main"))
        self.assertEqual((one["command"], one["here"]), ("switch", True))

    def test_commits_outside_main(self):
        [one] = self.judge(OLD, distance=(0, 1))
        self.assertIn("1 commit that main does not have", one["text"])

    def test_dirty_is_reported_next_to_the_distance(self):
        dirty, behind = self.judge(OLD + "-dirty", distance=(3, 0))
        self.assertIn("uncommitted changes", dirty["text"])
        self.assertIn("3 commits behind", behind["text"])
        self.assertEqual(levels(self.judge(NEW + "-dirty")), ["warning"])

    def test_commit_unknown_to_the_clone(self):
        [one] = self.judge(OLD)
        self.assertEqual(one["level"], "warning")
        self.assertIn("main is at bbbbbbb", one["text"])

    def test_without_network_or_commit_only_a_note(self):
        self.assertEqual(levels(self.judge(OLD, newest=None)), ["note"])
        self.assertEqual(levels(self.judge(None)), ["note"])


class Restart(unittest.TestCase):
    LINKS = {"kernel": "/nix/store/k1", "initrd": "/nix/store/i1", "kernel-modules": "/nix/store/m1"}

    def test_same_kernel_needs_no_restart(self):
        self.assertEqual(doctor.judge_restart({"booted": self.LINKS, "current": dict(self.LINKS)}), [])

    def test_each_part_counts(self):
        for part in self.LINKS:
            current = {**self.LINKS, part: "/nix/store/new"}
            [one] = doctor.judge_restart({"booted": self.LINKS, "current": current})
            self.assertEqual((one["level"], one["text"]), ("warning", f"restart needed: new {part}"))

    def test_another_system_with_the_same_kernel_needs_no_restart(self):
        """The mistake in the issue: the paths of the systems always differ."""
        with tempfile.TemporaryDirectory() as root:
            for system in ("booted-system", "current-system"):
                os.mkdir(f"{root}/{system}-path")
                os.symlink(f"{root}/{system}-path", f"{root}/{system}")
                for part in self.LINKS:
                    Path(root, part).touch()
                    os.symlink(f"{root}/{part}", f"{root}/{system}/{part}")
            real = os.path.realpath
            moved = lambda path, **more: real(path.replace("/run", root), **more)
            self.assertNotEqual(moved("/run/booted-system"), moved("/run/current-system"))
            with mock.patch("doctor.os.path.realpath", moved):
                self.assertEqual(doctor.judge_restart(doctor.probe_restart()), [])


class Disk(unittest.TestCase):
    def judge(self, percent, mount="/"):
        return doctor.judge_disk({mount: {"used": percent * GIB, "free": (100 - percent) * GIB}})

    def test_thresholds(self):
        self.assertEqual(self.judge(79), [])
        self.assertEqual(levels(self.judge(80)), ["warning"])
        self.assertEqual(levels(self.judge(89)), ["warning"])
        self.assertEqual(levels(self.judge(90)), ["failure"])

    def test_text(self):
        [one] = self.judge(94, "/boot")
        self.assertEqual(one["text"], "disk /boot is 94 % full, 6.0 GiB free")


class Units(unittest.TestCase):
    def test_healthy(self):
        self.assertEqual(doctor.judge_units([]), [])

    def test_failed(self):
        [one] = doctor.judge_units(["backup.service"])
        self.assertEqual((one["level"], one["command"]), ("failure", "systemctl status backup.service"))
        [one] = doctor.judge_units(["backup.service"], "--user ")
        self.assertEqual(one["command"], "systemctl --user status backup.service")


class Memory(unittest.TestCase):
    def test_healthy(self):
        self.assertEqual(doctor.judge_oom([]), [])

    def test_killed(self):
        [one] = doctor.judge_oom([
            "Out of memory: Killed process 12 (nix) total-vm:1kB",
            "Memory cgroup out of memory: Killed process 13 (Web Content) total-vm:1kB",
            "Out of memory: Killed process 14 (nix) total-vm:1kB",
        ])
        self.assertEqual(one["level"], "warning")
        self.assertIn("3 programs killed", one["text"])
        self.assertIn("(Web Content, nix)", one["text"])

    def test_unreadable_journal_is_not_healthy(self):
        with mock.patch("doctor.os.access", return_value=False):
            with self.assertRaises(PermissionError):
                doctor.probe_oom()


class Tailnet(unittest.TestCase):
    def judge(self, days=None, state="Running", online=True):
        expiry = days and doctor.datetime.fromtimestamp(NOW + days * DAY, doctor.timezone.utc)
        return doctor.judge_tailnet({
            "state": state,
            "online": online,
            "key_expiry": expiry and expiry.strftime("%Y-%m-%dT%H:%M:%SZ"),
        }, NOW)

    def test_healthy(self):
        self.assertEqual(self.judge(30), [])
        self.assertEqual(self.judge(None), [])  # expiry turned off

    def test_key_runs_out(self):
        self.assertEqual(levels(self.judge(29)), ["warning"])
        self.assertEqual(levels(self.judge(14)), ["warning"])
        self.assertEqual(levels(self.judge(13)), ["failure"])
        self.assertIn("has run out", self.judge(-1)[0]["text"])

    def test_not_connected(self):
        self.assertEqual(levels(self.judge(90, state="NeedsLogin")), ["failure"])
        self.assertEqual(levels(self.judge(90, online=False)), ["failure"])


class Worktrees(unittest.TestCase):
    def judge(self, age=31, created=31, skipped=0, **more):
        tree = {
            "path": "/w/a b", "repo": "/r", "dirty": False, "unpushed": 0, "secrets": [],
            "commit_time": NOW - age * DAY - 1, "created": NOW - created * DAY - 1, **more,
        }
        return doctor.judge_worktrees({"worktrees": [tree], "skipped": skipped}, NOW)

    def test_leftover(self):
        [one] = self.judge()
        self.assertEqual((one["level"], one["command"]), ("warning", "git -C /r worktree remove '/w/a b'"))

    def test_recent_is_in_use(self):
        self.assertEqual(self.judge(age=29), [])
        self.assertEqual(self.judge(age=300, created=2), [])

    def test_never_suggests_losing_work(self):
        for work in ({"dirty": True}, {"unpushed": 1}, {"dirty": None}, {"unpushed": None}):
            self.assertEqual(self.judge(**work), [], work)
        self.assertEqual(levels(self.judge(error="git failed")), ["note"])

    def test_ignored_secrets_get_no_delete_command(self):
        [one] = self.judge(secrets=["app/.env.local"])
        self.assertEqual(one["command"], "")
        self.assertIn("app/.env.local", one["text"])

    def test_skipped_are_mentioned(self):
        self.assertEqual(levels(self.judge(age=1, skipped=5)), ["note"])

    def test_status(self):
        self.assertEqual(doctor.parse_status(""), (False, []))
        self.assertEqual(doctor.parse_status("!! node_modules/\n!! app/.env\n"), (False, ["app/.env"]))
        self.assertEqual(doctor.parse_status("?? new\n!! node_modules/\n"), (True, []))

    def test_list_leaves_out_the_repository_and_locked_ones(self):
        text = (
            "worktree /r\nHEAD a\nbranch refs/heads/main\n\n"
            "worktree /w/a b\nHEAD a\ndetached\n\n"
            "worktree /w/c\nHEAD a\nlocked in use\n\n"
            "worktree /w/d\nHEAD a\nprunable gone\n\n"
        )
        self.assertEqual(doctor.parse_worktree_list(text), ["/w/a b"])


class WorktreeProbe(unittest.TestCase):
    """Against real git: what counts as pushed and as dirty."""

    def git(self, where, *arguments):
        date = f"@{int(doctor.time.time()) - 60 * DAY} +0000"
        subprocess.run(
            ["git", "-c", "user.name=t", "-c", "user.email=t@example.org", "-C", str(where), *arguments],
            check=True, capture_output=True,
            env={**os.environ, "GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date},
        )

    def test_only_the_clean_and_pushed_one(self):
        with tempfile.TemporaryDirectory() as root:
            home, repo = Path(root), Path(root, "repo")
            self.git(home, "init", "--bare", "origin.git")
            self.git(home, "clone", "origin.git", "repo")
            self.git(repo, "commit", "--allow-empty", "-m", "first")
            self.git(repo, "push", "origin", "HEAD")
            trees = home / ".t3/worktrees/repo"
            for name in ("clean", "dirty", "unpushed"):
                self.git(repo, "worktree", "add", "-b", name, str(trees / name))
                long_ago = doctor.time.time() - 50 * DAY
                os.utime(repo / ".git/worktrees" / name / "commondir", (long_ago, long_ago))
            (trees / "dirty/file").touch()
            self.git(trees / "unpushed", "commit", "--allow-empty", "-m", "only here")

            with mock.patch("doctor.Path.home", return_value=home):
                scan = doctor.probe_worktrees()
            self.assertEqual(len(scan["worktrees"]), 3, scan)
            [one] = doctor.judge_worktrees(scan, doctor.time.time())
            self.assertIn("worktrees/repo/clean:", one["text"])


class DevServers(unittest.TestCase):
    def judge(self, *argv, age=2 * DAY, main_pids=()):
        orphan = {"pid": 7, "ppid": 1, "age": age, "argv": list(argv)}
        return doctor.judge_processes({"orphans": [orphan], "main_pids": list(main_pids)})

    def test_found(self):
        for argv in (
            ["node", "/p/node_modules/.bin/vite", "--host"],
            ["/nix/store/x/bin/node", "--inspect", "/p/node_modules/vite/bin/vite.js"],
            ["next-server (v16.0.0)"],
            ["node", "/p/node_modules/.bin/next", "dev"],
            ["npm run dev"],
            ["pnpm", "dev:web"],
        ):
            [one] = self.judge(*argv)
            self.assertEqual((one["level"], one["command"]), ("warning", "kill 7"), argv)

    def test_other_programs_are_left_alone(self):
        for argv in (
            ["node", "/p/server.js"],
            ["node", "/p/vite-tools/index.js"],
            ["node", "/p/node_modules/.bin/next", "build"],
            ["vim", "vite"],
            ["syncthing", "serve"],
            [],
        ):
            self.assertEqual(self.judge(*argv), [], argv)

    def test_young_or_owned_by_a_unit(self):
        self.assertEqual(self.judge("vite", age=DAY / 2), [])
        self.assertEqual(self.judge("vite", main_pids=[7]), [])


class Hosts(unittest.TestCase):
    def test_same_host(self):
        self.assertTrue(doctor.same_host("vps-nixos", "vpsNixos"))
        self.assertTrue(doctor.same_host("desktopnixos.example.ts.net", "desktopNixos"))
        self.assertFalse(doctor.same_host("laptopnixos", "desktopNixos"))

    def test_answers(self):
        self.assertEqual(doctor.read_answer(0, 'greeting\n{"now": 1}\n', ""), ({"now": 1}, None))
        for code, stderr, status, text in (
            (255, "ssh: connect to host x port 22: Connection timed out", "offline", "offline"),
            (255, "x@y: Permission denied (publickey).", "failure", "Permission denied"),
            (255, "ssh: Could not resolve hostname x", "failure", "resolve"),
            (127, "fish: Unknown command: python3", "failure", "python3 is not installed"),
            (1, "Traceback\nValueError: x", "failure", "ValueError: x"),
            (0, "", "failure", "no readable answer"),
        ):
            report, problem = doctor.read_answer(code, "", stderr)
            self.assertIsNone(report)
            self.assertEqual(problem[0], status)
            self.assertIn(text, problem[1])


class Whole(unittest.TestCase):
    HEALTHY = {
        "version": {"value": NEW},
        "restart": {"value": {"booted": Restart.LINKS, "current": Restart.LINKS}},
        "disk": {"value": {"/": {"used": 1, "free": 9}}},
        "units": {"value": []},
        "user-units": {"value": []},
        "memory": {"value": []},
        "tailnet": {"value": {"state": "Running", "online": True, "key_expiry": None}},
        "worktrees": {"value": {"worktrees": [], "skipped": 0}},
        "dev-servers": {"value": {"orphans": [], "main_pids": []}},
    }

    def doctor(self, *answers):
        """Exit code and output for hosts a, b, … with these answers."""
        hosts = dict(zip("abc", answers))
        out = io.StringIO()
        with (
            mock.patch("doctor.ask", lambda host, _: hosts[host]),
            mock.patch("doctor.is_local", return_value=False),
            mock.patch("doctor.newest_commit", return_value=NEW),
            mock.patch("sys.argv", ["doctor", *hosts]),
            contextlib.redirect_stdout(out),
        ):
            return doctor.main(), out.getvalue().splitlines()

    def report(self, **facts):
        return {"hostname": "aNixos", "now": NOW, "facts": {**self.HEALTHY, **facts}}, None

    def test_every_check_is_judged(self):
        self.assertEqual(set(doctor.PROBES), set(self.HEALTHY))

    def test_healthy_is_one_line(self):
        self.assertEqual(self.doctor(self.report()), (0, ["a  ok       all good"]))

    def test_failure_sets_the_exit_code_and_offline_does_not(self):
        offline = (None, ("offline", "offline"))
        self.assertEqual(self.doctor(offline), (0, ["a  offline  not reachable, not checked"]))
        code, lines = self.doctor(self.report(units={"value": ["x.service"]}), offline)
        self.assertEqual(code, 1)
        self.assertEqual(lines[0], "a  failure  unit x.service failed  ->  ssh -t a 'systemctl status x.service'")

    def test_warning_alone_exits_with_0(self):
        code, [line] = self.doctor(self.report(disk={"value": {"/": {"used": 85, "free": 15}}}))
        self.assertEqual(code, 0)
        self.assertIn("warning", line)

    def test_a_check_that_could_not_run_is_said(self):
        code, lines = self.doctor(self.report(memory={"error": "no journal"}))
        self.assertEqual(code, 0)
        self.assertNotIn("all good", lines[0])
        self.assertIn("memory not checked: no journal", lines[1])

    def test_switch_runs_here_for_the_other_host(self):
        _, [line] = self.doctor(self.report(version={"value": NEW + "-dirty"}))
        self.assertIn("nh os switch -H aNixos --target-host a", line)
        self.assertNotIn("ssh -t", line)


if __name__ == "__main__":
    unittest.main()
