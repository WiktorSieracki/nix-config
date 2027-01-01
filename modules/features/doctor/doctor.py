"""Checks machines and prints only what needs attention. Changes nothing.

`probe` runs on the checked machine and collects raw facts. For another host
this very file is sent to its python3 over ssh, so nothing has to be installed
there. The `judge_*` functions turn facts into findings on this side.
"""

import argparse
import json
import math
import os
import re
import shlex
import shutil
import socket
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

REPO = "https://github.com/WiktorSieracki/nix-config"
CLONE = Path.home() / ".config/nix-config"
DAY = 86400

DISK_WARNING, DISK_FAILURE = 80, 90
KEY_WARNING, KEY_FAILURE = 30, 14
OOM_DAYS = 30
WORKTREE_DAYS = 30
DEV_SERVER_DAYS = 1

# Together under 30 seconds: what a probe may spend fits into HOST_TIMEOUT.
CONNECT_TIMEOUT = 6
COMMAND_TIMEOUT = 8
WORKTREE_BUDGET = 10
HOST_TIMEOUT = 25
MAX_WORKTREES = 200

WARNING, FAILURE, NOTE = "warning", "failure", "note"


# ── probe: runs on the checked machine ──────────────────────────────────────


def run(*command, timeout=COMMAND_TIMEOUT, **options):
    return subprocess.run(
        command,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        errors="replace",
        timeout=timeout,
        **options,
    )


def output(*command, **options):
    done = run(*command, **options)
    if done.returncode != 0:
        reason = done.stderr.strip().splitlines()
        raise RuntimeError(reason[-1] if reason else f"{command[0]} failed")
    return done.stdout


def probe_version():
    return json.loads(output("nixos-version", "--json")).get("configurationRevision")


def probe_restart():
    def links(system):
        return {
            part: os.path.realpath(f"/run/{system}/{part}", strict=True)
            for part in ("kernel", "initrd", "kernel-modules")
        }

    return {"booted": links("booted-system"), "current": links("current-system")}


def probe_disk():
    found = {}
    for mount in ("/", "/boot"):
        if mount != "/" and not os.path.ismount(mount):
            continue
        fs = os.statvfs(mount)
        found[mount] = {
            "used": (fs.f_blocks - fs.f_bfree) * fs.f_frsize,
            "free": fs.f_bavail * fs.f_frsize,
        }
    return found


def probe_units(*scope):
    command = ["systemctl", *scope, "list-units", "--failed", "--output=json"]
    return [unit["unit"] for unit in json.loads(output(*command))]


def probe_oom():
    journals = [
        path
        for root in ("/var/log/journal", "/run/log/journal")
        for path in Path(root).glob("*/system.journal")
    ]
    # Without the right journalctl says "no entries", as on a healthy machine.
    if not any(os.access(path, os.R_OK) for path in journals):
        raise PermissionError("this account may not read the system journal")
    # Not `-k`, which means this boot only. Exit code 1 is "nothing found".
    done = run(
        "journalctl", "--quiet", "_TRANSPORT=kernel", f"--since=-{OOM_DAYS}days",
        "--grep=Killed process", "--output=json", "--output-fields=MESSAGE",
    )
    if done.returncode not in (0, 1) or done.stderr.strip():
        raise RuntimeError(done.stderr.strip() or "journalctl failed")
    return [str(json.loads(line).get("MESSAGE")) for line in done.stdout.splitlines()]


def probe_tailnet():
    if not shutil.which("tailscale"):
        raise FileNotFoundError("tailscale is not installed")
    # Exits with 1 when logged out, and still prints the state.
    status = json.loads(run("tailscale", "status", "--json").stdout)
    me = status.get("Self") or {}
    return {
        "state": status.get("BackendState"),
        "online": me.get("Online", False),
        "key_expiry": me.get("KeyExpiry"),
    }


def git(directory, *arguments, timeout=COMMAND_TIMEOUT):
    # The defaults of git write to the index and may start a daemon or a
    # download. A check must do none of that.
    return output(
        "git", "-C", str(directory), "-c", "core.fsmonitor=false", *arguments,
        timeout=timeout,
        env={**os.environ, "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1"},
    )


def parse_worktree_list(text):
    """Linked worktrees in `git worktree list --porcelain`: the first one is the
    repository itself, a locked one is in use on purpose."""
    found = []
    for block in text.strip().split("\n\n")[1:]:
        lines = block.splitlines()
        keys = {line.split(" ", 1)[0] for line in lines}
        if not keys & {"locked", "prunable", "bare"}:
            found.append(lines[0].removeprefix("worktree "))
    return found


def parse_status(text):
    """`git status --porcelain --ignored` as (uncommitted work, ignored .env
    files). Git deletes ignored files together with the worktree."""
    lines = text.splitlines()
    ignored = [line[3:].strip('"') for line in lines if line.startswith("!! ")]
    secrets = [path for path in ignored if os.path.basename(path).startswith(".env")]
    return len(lines) > len(ignored), secrets


def probe_worktrees():
    if not shutil.which("git"):
        raise FileNotFoundError("git is not installed")
    deadline = time.monotonic() + WORKTREE_BUDGET

    def left():
        return max(0.1, min(COMMAND_TIMEOUT, deadline - time.monotonic()))

    def repository(link):
        # "gitdir: <repository>/.git/worktrees/<name>"
        gitdir = link.read_text().removeprefix("gitdir: ").strip()
        return gitdir.rpartition("/worktrees/")[0]

    def look(pair):
        repo, path = pair
        found = {"path": path, "repo": repo.removesuffix("/.git")}
        try:
            found["commit_time"] = int(git(path, "log", "-1", "--format=%ct", timeout=left()))
            gitdir = git(path, "rev-parse", "--absolute-git-dir", timeout=left()).strip()
            # Written once, when the worktree is made.
            found["created"] = int(os.stat(f"{gitdir}/commondir").st_mtime)
            if time.time() - max(found["commit_time"], found["created"]) > WORKTREE_DAYS * DAY:
                status = git(path, "status", "--porcelain", "--ignored", timeout=left())
                found["dirty"], found["secrets"] = parse_status(status)
                found["unpushed"] = int(
                    git(path, "rev-list", "--count", "HEAD", "--not", "--remotes", timeout=left())
                )
        except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired) as error:
            found["error"] = str(error)
        return found

    def worktrees(repo):
        try:
            return [(repo, path) for path in parse_worktree_list(
                git(repo, "worktree", "list", "--porcelain", timeout=left()))]
        except (OSError, RuntimeError, subprocess.TimeoutExpired):
            return []

    links = (Path.home() / ".t3/worktrees").glob("*/*/.git")
    repos = sorted({repository(link) for link in links if link.is_file()} - {""})
    with ThreadPoolExecutor(8) as pool:
        pairs = [pair for found in pool.map(worktrees, repos) for pair in found]
        looked = list(pool.map(look, pairs[:MAX_WORKTREES]))
    return {"worktrees": looked, "skipped": max(0, len(pairs) - MAX_WORKTREES)}


def probe_processes():
    """The account's processes whose parent is pid 1 or its systemd manager."""
    uptime = float(Path("/proc/uptime").read_text().split()[0])
    ticks = os.sysconf("SC_CLK_TCK")
    mine, managers = [], {1}
    for entry in Path("/proc").glob("[0-9]*"):
        try:
            if entry.stat().st_uid != os.getuid():
                continue
            argv = (entry / "cmdline").read_bytes().decode(errors="replace").split("\0")
            # The name in parentheses may hold spaces.
            fields = (entry / "stat").read_text().rpartition(")")[2].split()
        except OSError:
            continue  # Gone in the meantime.
        pid = int(entry.name)
        if os.path.basename(argv[0]) == "systemd" and "--user" in argv:
            managers.add(pid)
        mine.append({
            "pid": pid,
            "ppid": int(fields[1]),
            "age": uptime - int(fields[19]) / ticks,
            "argv": [part for part in argv if part],
        })
    orphans = [process for process in mine if process["ppid"] in managers]

    main_pids = []
    for scope in ([], ["--user"]):
        text = output(
            "systemctl", *scope, "show", "*", "--type=service", "--state=running",
            "--property=MainPID", "--value",
        )
        main_pids += [int(line) for line in text.split()]
    return {"orphans": orphans, "main_pids": main_pids}


PROBES = {
    "version": probe_version,
    "restart": probe_restart,
    "disk": probe_disk,
    "units": probe_units,
    "user-units": lambda: probe_units("--user"),
    "memory": probe_oom,
    "tailnet": probe_tailnet,
    "worktrees": probe_worktrees,
    "dev-servers": probe_processes,
}


def probe():
    # Missing in a shell without a login session, and `--user` needs it.
    os.environ.setdefault("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}")

    def one(check):
        try:
            return {"value": check()}
        except Exception as error:  # One broken check must not hide the others.
            return {"error": str(error) or type(error).__name__}

    with ThreadPoolExecutor(len(PROBES)) as pool:
        facts = dict(zip(PROBES, pool.map(one, PROBES.values())))
    return {"hostname": socket.gethostname(), "now": time.time(), "facts": facts}


# ── judging: pure functions, facts in, findings out ─────────────────────────


def finding(level, text, command="", here=False):
    """`here`: the command belongs on this machine, not on the checked one."""
    return {"level": level, "text": text, "command": command, "here": here}


def plural(count, noun):
    return f"{count} {noun}" + ("" if count == 1 else "s")


def judge_version(revision, newest, distance, switch):
    """`newest`: commit of main, None if GitHub did not answer. `distance`:
    (commits behind, commits not on main), None if the clone lacks a commit."""
    if not revision:
        return [finding(NOTE, "version not checked: this system does not know its commit")]
    commit = revision.removesuffix("-dirty")
    found = []
    if revision != commit:
        text = f"runs a build with uncommitted changes, made on commit {commit[:7]}"
        found.append(finding(WARNING, text, switch, here=True))
    if newest is None:
        found.append(finding(NOTE, "version not compared with main: GitHub did not answer"))
    elif commit != newest:
        text = f"runs commit {commit[:7]}, main is at {newest[:7]}"
        if distance:
            behind, extra = distance
            text = f"{plural(behind, 'commit')} behind main"
            if extra:
                text += f", with {plural(extra, 'commit')} that main does not have"
        found.append(finding(WARNING, text, switch, here=True))
    return found


def judge_restart(links):
    """The paths of the systems differ after every switch. Only a new kernel,
    initrd or set of modules waits for a restart."""
    changed = [part for part, path in links["current"].items() if links["booted"][part] != path]
    if not changed:
        return []
    return [finding(WARNING, f"restart needed: new {', '.join(changed)}", "sudo systemctl reboot")]


def judge_disk(mounts):
    found = []
    for mount, size in mounts.items():
        # Rounded up like `df`, so that both show the same number.
        percent = math.ceil(100 * size["used"] / max(1, size["used"] + size["free"]))
        if percent < DISK_WARNING:
            continue
        found.append(finding(
            FAILURE if percent >= DISK_FAILURE else WARNING,
            f"disk {mount} is {percent} % full, {size['free'] / 2**30:.1f} GiB free",
            # Old generations fill /boot as well, with their kernels.
            "nh clean all --keep-since 14d --keep 5 --ask",
        ))
    return found


def judge_units(units, scope=""):
    kind = "user unit" if scope else "unit"
    return [
        finding(FAILURE, f"{kind} {unit} failed", f"systemctl {scope}status {shlex.quote(unit)}")
        for unit in units
    ]


def judge_oom(messages):
    names = [re.search(r"Killed process \d+ \((.*?)\)", message) for message in messages]
    killed = [match[1] for match in names if match]
    if not killed:
        return []
    programs = ", ".join(sorted(set(killed)))
    count = plural(len(killed), "program")
    return [finding(
        WARNING,
        f"out of memory: {count}"
        f" killed in the last {OOM_DAYS} days ({programs})",
        f'journalctl _TRANSPORT=kernel --since=-{OOM_DAYS}days --grep="Killed process"',
    )]


def judge_tailnet(tailnet, now):
    if tailnet["state"] != "Running" or not tailnet["online"]:
        return [finding(FAILURE, f"not connected to the tailnet (state: {tailnet['state']})", "sudo tailscale up")]
    if not tailnet["key_expiry"]:
        return []  # Expiry is turned off for this machine.
    expiry = datetime.strptime(tailnet["key_expiry"][:19], "%Y-%m-%dT%H:%M:%S")
    days = math.floor((expiry.replace(tzinfo=timezone.utc).timestamp() - now) / DAY)
    if days >= KEY_WARNING:
        return []
    return [finding(
        FAILURE if days < KEY_FAILURE else WARNING,
        f"tailnet key runs out in {plural(days, 'day')}" if days >= 0 else "tailnet key has run out",
        "xdg-open https://login.tailscale.com/admin/machines",
        here=True,
    )]


def judge_worktrees(scan, now):
    found, unknown = [], scan["skipped"]
    for tree in scan["worktrees"]:
        if "error" in tree:
            unknown += 1
            continue
        days = int((now - tree["commit_time"]) / DAY)
        # A new worktree of a quiet project has an old commit too.
        if min(days, (now - tree["created"]) / DAY) <= WORKTREE_DAYS:
            continue
        # Anything but a clear "no" counts as work that could be lost.
        if tree.get("dirty") is not False or tree.get("unpushed") != 0:
            continue
        text = f"leftover worktree {tree['path']}: clean and pushed, last commit {days} days ago"
        command = f"git -C {shlex.quote(tree['repo'])} worktree remove {shlex.quote(tree['path'])}"
        if tree["secrets"]:
            # These may exist nowhere else, so no command that deletes them.
            text += f", but git ignores {', '.join(tree['secrets'])} in it: look there first"
            command = ""
        found.append(finding(WARNING, text, command))
    if unknown:
        found.append(finding(NOTE, f"{plural(unknown, 'worktree')} could not be checked"))
    return found


def is_dev_server(argv):
    # npm and next write their whole title into one argument.
    words = [os.path.basename(word) for word in " ".join(argv).split()[:5]]
    if not words:
        return False
    if words[0] == "next-server":
        return True
    if words[0] in ("node", "bun", "sh", "bash"):
        words = [word for word in words[1:] if not word.startswith("-")]
    if not words:
        return False
    program = re.sub(r"\.[cm]?js$", "", words[0])
    if program in ("vite", "nodemon", "webpack-dev-server"):
        return "build" not in words
    if program in ("next", "nuxt", "astro"):
        return "dev" in words
    if program in ("npm", "pnpm", "yarn", "npm-cli"):
        return any(word == "dev" or word.startswith("dev:") for word in words)
    return False


def judge_processes(processes):
    return [
        finding(
            WARNING,
            f"development server without a parent for {plural(int(process['age'] / DAY), 'day')}:"
            f" {' '.join(process['argv'])[:80]}",
            f"kill {process['pid']}",
        )
        for process in processes["orphans"]
        if process["age"] > DEV_SERVER_DAYS * DAY
        and process["pid"] not in processes["main_pids"]
        and is_dev_server(process["argv"])
    ]


def judge(report, newest=None, distance=None, switch="nh os switch"):
    now = report["now"]
    judges = {
        "version": lambda value: judge_version(value, newest, distance, switch),
        "restart": judge_restart,
        "disk": judge_disk,
        "units": judge_units,
        "user-units": lambda value: judge_units(value, "--user "),
        "memory": judge_oom,
        "tailnet": lambda value: judge_tailnet(value, now),
        "worktrees": lambda value: judge_worktrees(value, now),
        "dev-servers": judge_processes,
    }
    found = []
    for check, judge_one in judges.items():
        fact = report["facts"][check]
        if "error" in fact:
            results = [finding(NOTE, f"{check} not checked: {fact['error']}")]
        else:
            results = judge_one(fact["value"])
        found += [{"check": check, **result} for result in results]
    return found


def status_of(findings):
    levels = {result["level"] for result in findings}
    return next((level for level in (FAILURE, WARNING) if level in levels), "ok")


# ── talking to the hosts ────────────────────────────────────────────────────


def same_host(name, hostname):
    """The tailnet and ssh names are spelled vps-nixos, the host vpsNixos."""
    plain = [value.split(".")[0].replace("-", "").lower() for value in (name, hostname)]
    return name == "localhost" or plain[0] == plain[1]


def is_local(host):
    done = run("ssh", "-G", host)
    target = re.search(r"^hostname (.+)$", done.stdout, re.MULTILINE)
    return same_host(target[1] if target else host, socket.gethostname())


def read_answer(code, stdout, stderr):
    """What the probe's process said: (report, None) or (None, (status, text))."""
    if code == 0:
        try:
            return json.loads(stdout.strip().splitlines()[-1]), None
        except (IndexError, ValueError):
            return None, (FAILURE, "the check gave no readable answer")
    reason = (stderr.strip().splitlines() or [f"exit code {code}"])[-1]
    if code == 255 and re.search("timed out|No route to host|Host is down", stderr):
        return None, ("offline", "offline")
    if code == 255:
        return None, (FAILURE, f"cannot connect: {reason}")
    if code == 127:
        return None, (FAILURE, "cannot be checked: python3 is not installed there")
    return None, (FAILURE, f"the check failed: {reason}")


def ask(host, local):
    python = [sys.executable] if local else [
        "ssh", "-T", "-o", "BatchMode=yes", "-o", f"ConnectTimeout={CONNECT_TIMEOUT}", host, "python3",
    ]
    try:
        done = subprocess.run(
            [*python, "-I", "-", "--probe"],
            input=Path(__file__).read_text(),
            capture_output=True,
            text=True,
            errors="replace",
            timeout=HOST_TIMEOUT,
        )
    except subprocess.TimeoutExpired:
        return None, (FAILURE, f"no answer within {HOST_TIMEOUT} seconds")
    return read_answer(done.returncode, done.stdout, done.stderr)


def newest_commit():
    try:
        text = output(
            "git", "ls-remote", REPO, "refs/heads/main",
            env={**os.environ, "GIT_TERMINAL_PROMPT": "0"},
        )
        return text.split()[0]
    except (OSError, RuntimeError, IndexError, subprocess.TimeoutExpired):
        return None


def distance_to(newest, revision):
    """Counted in the local clone as it is: fetching would change it."""
    if not newest or not revision:
        return None
    commit = revision.removesuffix("-dirty")
    try:
        behind = git(CLONE, "rev-list", "--count", f"{commit}..{newest}")
        extra = git(CLONE, "rev-list", "--count", f"{newest}..{commit}")
        return int(behind), int(extra)
    except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired):
        return None


def check(host, newest):
    """`host` None is this machine; `newest` a future with main's commit."""
    local = host is None or is_local(host)
    name = host or socket.gethostname()
    report, problem = ask(host, local)
    if problem:
        status, text = problem
        level = NOTE if status == "offline" else FAILURE
        return {"host": name, "status": status, "findings": [
            {"check": "connection", "level": level, "text": text, "command": ""}]}

    switch = f"git -C {CLONE} pull --ff-only && nh os switch"
    if not local:
        switch += f" -H {report['hostname']} --target-host {host}"
    revision = report["facts"]["version"].get("value")
    findings = judge(report, newest.result(), distance_to(newest.result(), revision), switch)
    for result in findings:
        if not result.pop("here") and result["command"] and not local:
            result["command"] = f"ssh -t {host} {shlex.quote(result['command'])}"
    return {"host": name, "status": status_of(findings), "findings": findings}


def render(results):
    width = max(len(result["host"]) for result in results)
    lines = []
    for result in results:
        host, findings = result["host"].ljust(width), result["findings"]
        if result["status"] == "ok":
            text = "nothing wrong in what could be checked" if findings else "all good"
            lines.append(f"{host}  ok       {text}")
        for one in findings:
            level = "offline" if result["status"] == "offline" else one["level"]
            text = "not reachable, not checked" if level == "offline" else one["text"]
            lines.append(f"{host}  {level:7}  {text}" + (f"  ->  {one['command']}" if one["command"] else ""))
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(
        prog="doctor",
        description="Check machines and print only what needs attention. Changes nothing.",
        epilog="Exit code: 1 when there is a failure, 0 with warnings only or an offline host.",
    )
    parser.add_argument("hosts", nargs="*", metavar="host", help="ssh name of a machine (default: this one)")
    parser.add_argument("--json", action="store_true", help="print JSON, for agents and scripts")
    parser.add_argument("--probe", action="store_true", help=argparse.SUPPRESS)
    options = parser.parse_args()
    if options.probe:
        print(json.dumps(probe()))
        return 0

    hosts = list(dict.fromkeys(options.hosts)) or [None]
    with ThreadPoolExecutor(len(hosts) + 1) as pool:
        newest = pool.submit(newest_commit)
        results = list(pool.map(lambda host: check(host, newest), hosts))
    print(json.dumps({"hosts": results}, indent=2) if options.json else render(results))
    return 1 if any(result["status"] == FAILURE for result in results) else 0


if __name__ == "__main__":
    sys.exit(main())
