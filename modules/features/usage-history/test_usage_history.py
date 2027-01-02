import json
import os
import sqlite3
import tempfile
import unittest
from pathlib import Path

import collect
import report
from collect import DAY, OTHER, Names

NOW = 1_800_000_000
DAY_START = NOW - NOW % DAY
GIB = 2**30
HASH = "a" * 32
STORE = f"/nix/store/{HASH}-"


def names(**packages):
    return Names({f"{STORE}{name}": set(commands) for name, commands in packages.items()})


NAMES = names(jq=["jq"], chat=["bitwarden"], web=["firefox"], long=["xdg-desktop-portal-gnome"], td=["com.t3tools.T3Code"])


def record(comm, uid=1000, pid=7, cpu=0, elapsed=1.0, flag=0, version=3):
    """One `struct acct_v3`; `cpu` in hundredths of a second, below 8192."""
    return collect.RECORD.pack(
        flag, version, 0, 0, uid, 100, pid, 1, NOW, elapsed * 100, cpu, 0, 0, 0, 0, 0, 0, 0, comm.encode()
    )


class UnitNames(unittest.TestCase):
    def test_names_survive_a_restart(self):
        for raw, name in {
            "tailscaled.service": "tailscaled.service",
            "app-niri-firefox-4640.scope": "app-firefox",
            f"app-niri-{HASH}\\x2dghostty\\x2dserver-2768.scope": "app-ghostty-server",
            "app-com.t3tools.T3Code-8644.scope": "app-com.t3tools.T3Code",
            "app-bitwarden@autostart.service": "app-bitwarden.service",
            "dbus-:1.2-org.freedesktop.secrets@1.service": "dbus-org.freedesktop.secrets.service",
            "t3code-claude-7ea60e9b.scope": "t3code-claude",
            f"docker-{'0f' * 32}.scope": "docker",
            "run-p8637-i8638.service": "run.service",
            "session-3.scope": "session",
            "home-manager-work.service": "home-manager-work.service",
        }.items():
            self.assertEqual(collect.unit_name(raw), name, raw)

    def test_the_instance_may_be_private(self):
        self.assertEqual(collect.unit_name("backup@home-me-secret.service"), "backup@.service")


class ProgramNames(unittest.TestCase):
    def process(self, exe, comm, unit=""):
        return NAMES.of_process(exe, comm, unit)

    def test_wrapped_and_shortened_names(self):
        self.assertEqual(NAMES.of_comm("firefox"), "firefox")
        self.assertEqual(NAMES.of_comm(".firefox-wrappe"), "firefox")
        self.assertEqual(NAMES.of_comm("xdg-desktop-por"), "xdg-desktop-portal-gnome")

    def test_what_a_process_calls_itself_is_not_trusted(self):
        self.assertEqual(self.process(f"{STORE}web/lib/firefox", "Isolated Web Co"), "firefox")
        self.assertEqual(self.process("/home/me/my-secret", "my-secret"), OTHER)
        self.assertEqual(self.process(f"{STORE}python3/bin/python3.14", "my-secret"), "python3.14")
        self.assertIsNone(NAMES.of_comm("my-secret"))

    def test_shared_binaries(self):
        self.assertEqual(self.process(f"{STORE}node/bin/node", "jq"), "jq")
        electron = f"{STORE}electron/libexec/electron/electron"
        self.assertEqual(self.process(electron, "electron", "app-bitwarden.service"), "bitwarden")
        self.assertEqual(self.process(electron, "electron", "session"), "electron")

    def test_units_name_programs(self):
        self.assertEqual(NAMES.of_unit("app-Firefox"), "firefox")
        self.assertEqual(NAMES.of_unit("app-org.mozilla.firefox"), "firefox")
        self.assertIsNone(NAMES.of_unit("tailscaled.service"))


class Packages(unittest.TestCase):
    def test_wrappers_keep_their_own_package(self):
        """A real profile links into the store; only the links matter here."""
        with tempfile.TemporaryDirectory() as root:
            profile = Path(root)
            (profile / "bin").mkdir()
            (profile / "share/applications").mkdir(parents=True)
            os.symlink(f"{STORE}chat-wayland/bin/chat", profile / "bin/chat")
            os.symlink(f"{STORE}chat-wayland/share/applications/org.Chat.desktop",
                       profile / "share/applications/org.Chat.desktop")
            os.symlink(f"{STORE}only-entry/share/applications/x.desktop", profile / "share/applications/x.desktop")
            self.assertEqual(collect.installed_packages([profile]), {f"{STORE}chat-wayland": {"chat", "org.Chat"}})

    def test_a_missing_profile_is_no_problem(self):
        self.assertEqual(collect.installed_packages([Path("/nowhere")]), {})

    def test_key_without_version(self):
        self.assertEqual(collect.package_key(f"{STORE}todoist-electron-9.20.0"), "todoist-electron")


class Accounting(unittest.TestCase):
    def test_record(self):
        self.assertEqual(collect.RECORD.size, 64)
        [one] = collect.parse_accounting(record("jq", cpu=250, elapsed=4))
        self.assertEqual((one["comm"], one["cpu"], one["elapsed"]), ("jq", 2.5, 4))
        self.assertEqual(one["end"], NOW + 4)

    def test_large_numbers(self):
        self.assertEqual(collect.comp(0x1FFF), 8191)
        self.assertEqual(collect.comp((2 << 13) | 3), 3 * 64)

    def test_left_out(self):
        for skipped in (record("cc", uid=30001), record("sh", uid=100999), record("x", version=2), record("jq")[:40]):
            self.assertEqual(collect.parse_accounting(skipped), [])
        self.assertEqual(len(collect.parse_accounting(record("x", uid=61184) + record("y", uid=0))), 2)

    def test_reads_only_what_is_new(self):
        with tempfile.NamedTemporaryFile() as file:
            path = Path(file.name)
            path.write_bytes(record("a"))
            first, offset = collect.take_accounting(path, 0)
            with path.open("ab") as more:
                more.write(record("b"))
            second, offset = collect.take_accounting(path, offset)
            self.assertEqual([one["comm"] for one in first + second], ["a", "b"])
            path.write_bytes(record("c"))  # Turned off and on again.
            third, _ = collect.take_accounting(path, offset)
            self.assertEqual([one["comm"] for one in third], ["c"])

    def test_the_file_does_not_grow(self):
        with tempfile.NamedTemporaryFile() as file:
            path = Path(file.name)
            path.write_bytes(record("a") * (2**20 // 64 + 1))
            found, offset = collect.take_accounting(path, 0)
            self.assertEqual((len(found), offset, path.stat().st_size), (2**20 // 64 + 1, 0, 0))

    def test_missing_file(self):
        self.assertEqual(collect.take_accounting("/nowhere", 5), ([], 0))


class AddingUp(unittest.TestCase):
    def add(self, previous, cgroups=(), processes=None, ended=()):
        return collect.add_up(previous, cgroups, processes or {}, collect.parse_accounting(b"".join(ended)), NAMES)

    def test_only_the_difference_counts(self):
        before = {"cgroups": {"/a": 100}, "processes": {"7": [5, 10, "jq"]}}
        usage, _, used = self.add(before, [("/a", "a.service", 130, GIB)], {"7": (5, 12, "jq", 1000)})
        self.assertEqual(usage["service", "a.service"], [30, GIB])
        self.assertEqual(usage["program", "jq"], [2, 1000])
        self.assertEqual(used, {"jq": None})

    def test_restarted_service_and_reused_pid(self):
        before = {"cgroups": {"/a": 100}, "processes": {"7": [5, 10, "jq"]}}
        usage, _, _ = self.add(before, [("/a", "a.service", 3, 0)], {"7": (99, 11, "jq", 0)})
        self.assertEqual(usage["service", "a.service"][0], 3)
        self.assertEqual(usage["program", "jq"][0], 11)

    def test_first_sample_does_not_blame_this_hour_for_the_past(self):
        usage, _, _ = self.add(None, [("/a", "a.service", 9000, GIB)], {"7": (5, 9000, "jq", 1)})
        self.assertEqual(usage["service", "a.service"], [0, GIB])
        self.assertEqual(usage["program", "jq"][0], 0)

    def test_ended_program(self):
        before = {"cgroups": {}, "processes": {"7": [5, 2, "jq"]}}
        usage, runs, used = self.add(before, ended=[record("jq", cpu=250, elapsed=60)])
        self.assertEqual(usage["program", "jq"], [0.5, None])
        self.assertEqual((runs, used), ({"jq": (1, 60)}, {"jq": NOW + 60}))

    def test_rounding_in_the_record_is_no_new_time(self):
        before = {"cgroups": {}, "processes": {"7": [5, 2.6, "jq"]}}
        usage, _, _ = self.add(before, ended=[record("jq", cpu=250)])
        self.assertEqual(usage["program", "jq"][0], 0)

    def test_ended_while_the_sample_was_taken(self):
        before = {"cgroups": {}, "processes": {}}
        usage, _, _ = self.add(before, processes={"7": (5, 2, "jq", 0)}, ended=[record("jq", cpu=200)])
        self.assertEqual(usage["program", "jq"][0], 2)

    def test_a_fork_is_no_use(self):
        _, runs, used = self.add({"cgroups": {}, "processes": {}}, ended=[record("jq", flag=1)])
        self.assertEqual((runs, used), ({}, {}))

    def test_strangers_have_no_name(self):
        usage, runs, used = self.add({"cgroups": {}, "processes": {}}, ended=[record("my-secret", cpu=500)])
        self.assertEqual((list(usage), runs, used), ([("program", OTHER)], {}, {}))


class Storing(unittest.TestCase):
    def setUp(self):
        self.db = collect.open_database(":memory:")
        self.addCleanup(self.db.close)

    def sample(self, now, cpu=10, memory=GIB):
        collect.store(
            self.db, now, {("program", "jq"): [cpu, memory], ("program", "tiny"): [0.1, None]},
            {"jq": (2, 5.0)}, {"jq": None}, {"jq"},
        )

    def rows(self, query):
        return self.db.execute(query).fetchall()

    def test_hour_and_day_add_up(self):
        self.sample(DAY_START)
        self.sample(DAY_START + 300, memory=2 * GIB)
        self.sample(DAY_START + 3600)
        self.assertEqual(
            self.rows("SELECT span, cpu, samples, peak FROM usage ORDER BY span, start"),
            [("day", 30, 3, 2 * GIB), ("hour", 20, 2, 2 * GIB), ("hour", 10, 1, GIB)],
        )
        self.assertEqual(self.rows("SELECT count, longest FROM runs"), [(6, 5.0)])
        self.assertEqual(self.rows("SELECT count FROM samples"), [(3,)])

    def test_retention(self):
        self.sample(DAY_START)
        collect.store(self.db, DAY_START + 15 * DAY, {}, {}, {}, set())
        self.assertEqual(self.rows("SELECT span FROM usage"), [("day",)])
        self.assertEqual(self.rows("SELECT * FROM installed"), [])
        collect.store(self.db, DAY_START + 181 * DAY, {}, {}, {}, set())
        for table in ("usage", "runs", "used"):
            self.assertEqual(self.rows(f"SELECT * FROM {table}"), [], table)
        self.assertEqual(len(self.rows("SELECT * FROM samples")), 2)


class Heavy(unittest.TestCase):
    def judge(self, cpu, memory, before=None, samples=100):
        rows = [("hour", NOW - 3600, "service", "a", cpu * 3600, memory * GIB * samples, samples, 0)]
        if before:
            rows += [
                ("day", NOW - day * DAY, "service", "a", before[0] * 3600, before[1] * GIB, 1, 0) for day in range(3, 7)
            ]
        return report.judge_heavy(rows, NOW, 32)

    def test_ordinary_use(self):
        self.assertEqual(self.judge(1, 1), [])
        self.assertEqual(self.judge(5, 3, before=(4, 2)), [])

    def test_too_much_whatever_is_usual(self):
        [one] = self.judge(13, 8, before=(13, 8))
        self.assertEqual(len(one["reasons"]), 2)

    def test_more_than_usual(self):
        [one] = self.judge(3, 2, before=(0.5, 0.5))
        self.assertEqual(one["reasons"], [
            "3.0 hours of CPU time in 24 hours, usually 0.5", "2.0 GiB of memory, usually 0.5"])

    def test_a_moment_of_memory_is_fine(self):
        self.assertEqual(self.judge(0, 20, samples=3), [])


class Running(unittest.TestCase):
    UNITS = [{"name": "job.service", "Type": "oneshot"}, {"name": "web.service", "Type": "notify"}]

    def test_slow_start(self):
        def judge(*seconds, name="web.service"):
            return report.judge_slow_starts({name: [(NOW, one) for one in seconds]}, self.UNITS)

        self.assertEqual(judge(1, 1, 1, 2), [])
        self.assertEqual(judge(2, 2, 2, 7)[0]["usual_seconds"], 2)
        self.assertEqual(judge(12)[0]["usual_seconds"], None)
        self.assertEqual(judge(50, name="job.service"), [])
        self.assertEqual(judge(50, name="gone.service"), [])

    def test_job_that_takes_too_long(self):
        def judge(*seconds, when=NOW):
            return report.judge_long_jobs({"job.service": [(when, one) for one in seconds]}, self.UNITS, NOW, 0)

        self.assertEqual(judge(60, 60, 60, 90), [])
        self.assertEqual(judge(300, 300, 300, 800), [])
        self.assertEqual(judge(60, 60, 60, 1200)[0]["minutes"], 20)
        self.assertEqual(judge(60, 60, 60, 1200, when=NOW - 8 * DAY), [])

    def test_job_that_hangs(self):
        unit = {"name": "job.service", "Type": "oneshot", "ActiveState": "activating",
                "InactiveExitTimestampMonotonic": str(100 * 10**6)}
        self.assertEqual(report.judge_long_jobs({}, [unit], NOW, 200), [])
        [one] = report.judge_long_jobs({"job.service": [(NOW, 30)]}, [unit], NOW, 4000)
        self.assertEqual((one["state"], one["minutes"]), ("running", 65))

    def test_process_that_does_not_end(self):
        runs = [(1, "jq", 4, 2.0), (2, "jq", 4, 9.0), (1, "rare", 1, 2.0), (1, "patient", 9, 30000.0)]
        hours = 7 * 3600
        live = [{"name": name, "pid": pid, "age": age} for name, pid, age in (
            ("jq", 1, hours), ("jq", 2, 2 * hours), ("jq", 3, 60), ("jq", 4, hours), ("rare", 5, hours), ("patient", 6, hours))]
        [one] = report.judge_long_processes(live, runs, main_pids={4})
        self.assertEqual((one["name"], one["pids"], one["minutes"]), ("jq", [2, 1], 840))


def journal(message, unit="a.service", **more):
    return {"MESSAGE_ID": message, "UNIT": unit, "__REALTIME_TIMESTAMP": str(NOW * 10**6), **more}


class Failing(unittest.TestCase):
    def test_counts(self):
        [one] = report.judge_failures([
            journal(report.FAILED, UNIT_RESULT="exit-code", INVOCATION_ID="1"),
            journal(report.FAILED, UNIT_RESULT="timeout", INVOCATION_ID="2"), journal(report.RESTARTED)])
        self.assertEqual((one["failures"], one["restarts"], one["result"]), (2, 1, "timeout"))

    def test_an_answer_to_a_stop_is_no_failure(self):
        entries = [journal(report.MAIN_EXITED, EXIT_CODE="exited", EXIT_STATUS="130", INVOCATION_ID="1"),
                   journal(report.FAILED, UNIT_RESULT="exit-code", INVOCATION_ID="1")]
        self.assertEqual(report.judge_failures(entries), [])

    def test_doctor_without_command_lines_and_paths(self):
        findings = [{"check": check, "level": level, "text": ""} for check, level in (
            ("units", "failure"), ("memory", "note"), ("dev-servers", "warning"), ("worktrees", "warning"))]
        self.assertEqual([one["check"] for one in report.judge_doctor(findings)], ["units"])

    def test_crashes(self):
        def crash(exe, comm, cgroup="/user.slice/app-x-1.scope"):
            return journal(report.CRASHED, COREDUMP_EXE=exe, COREDUMP_COMM=comm, COREDUMP_CGROUP=cgroup)

        found = report.judge_crashes([
            crash(f"{STORE}web/bin/.firefox-wrapped", "Web Content"), crash("/home/me/my-secret", "my-secret"),
            crash("/x/jq", "jq", "/user.slice/app-t3code-agents.slice/t3code-claude-1.scope")], NAMES)
        self.assertEqual(sorted(one["name"] for one in found), [OTHER, "firefox"])


class Unused(unittest.TestCase):
    CATALOGUE = {"packages": {f"{STORE}jq-1.8": ["cli", "nix"], f"{STORE}big-on-demand": ["big"]},
                 "commands": {"docker": "docker"}}
    PACKAGES = {f"{STORE}jq-1.8": {"jq"}, f"{STORE}big-on-demand": {"big"}, f"{STORE}docker-29": {"docker"},
                f"{STORE}lvm2-2.0": {"lvs"}}

    def judge(self, used=(), days=40, first=0):
        """`first`: on which of the watched days the packages were installed."""
        start = DAY_START - days * DAY
        samples = [(start + day * DAY, 200) for day in range(days)]
        installed = [(collect.package_key(path), start + first * DAY + 600, NOW) for path in self.PACKAGES]
        programs = report.list_programs(self.PACKAGES, self.CATALOGUE, used, installed, samples)
        return programs, report.judge_unused(programs, samples)

    def test_only_what_somebody_chose(self):
        programs, _ = self.judge()
        self.assertEqual([(one["package"], one["features"]) for one in programs],
                         [("big-on-demand", ["big"]), ("docker", ["docker"]), ("jq", ["cli", "nix"])])

    def test_never_and_long_ago(self):
        _, unused = self.judge(used=[("docker", DAY_START - 35 * DAY)])
        self.assertEqual({one["package"]: one["unused_days"] for one in unused["programs"]}, {"jq": 40, "docker": 34})

    def test_used_lately(self):
        _, unused = self.judge(used=[("docker", NOW), ("jq", DAY_START - 5 * DAY)])
        self.assertEqual((unused["ready"], unused["programs"]), (True, []))

    def test_too_early_to_tell(self):
        _, unused = self.judge(days=12)
        self.assertEqual((unused["ready"], unused["watched_days"], unused["programs"]), (False, 12, []))

    def test_new_package_in_an_old_history(self):
        _, unused = self.judge(first=30)
        self.assertEqual(unused["programs"], [])


class WholeReport(unittest.TestCase):
    def test_without_any_source_it_still_answers(self):
        result = report.report("/nowhere/history.db", "/nowhere/packages.json")
        self.assertTrue(any("history not read" in note for note in result["notes"]))
        json.dumps(result)
        self.assertIn("not known yet: 0 of 30 days watched", report.render(result))

    def test_the_database_is_opened_for_reading_only(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root, "history.db")
            collect.open_database(path).close()
            before = path.read_bytes()
            report.report(path, "/nowhere")
            self.assertEqual(path.read_bytes(), before)
            self.assertEqual(os.listdir(root), ["history.db"])
            with self.assertRaises(sqlite3.OperationalError):
                report.read_database(Path(root, "new.db"))


if __name__ == "__main__":
    unittest.main()
