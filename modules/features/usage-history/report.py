"""`usage-history`: what the history says. Reads only, as any member of `wheel`.

`read_*` collect facts: the database, the journal, systemd, `doctor`. The
`judge_*` functions turn them into findings and can be tested without any.
"""

import argparse
import json
import os
import re
import socket
import sqlite3
import subprocess
import time
from collections import Counter, defaultdict
from pathlib import Path
from statistics import median

from collect import DAY, KEEP_DAYS, OTHER, Names, installed_packages, package_key, read_processes, unit_name
from program_names import AGENT_CGROUP

DATABASE = "/var/lib/usage-history/history.db"
CATALOGUE = "/etc/usage-history/packages.json"
SAMPLE_MINUTES = 5
JOURNAL_DAYS = 30

# What counts as strange. Shown in the JSON, so that a reader can disagree.
LIMITS = {
    "unused_days": 30,  # days the computer was on, not calendar days
    "cpu_hours_per_day": 12,
    "cpu_hours_unusual": 2,  # together with `times_usual`
    "memory_share": 0.15,
    "memory_unusual_gib": 1,  # together with 2x the usual amount
    "times_usual": 3,
    "start_seconds": 10,
    "job_minutes": 10,
    "process_hours": 6,
    "failing_days": 7,
}

STARTING = "7d4958e842da4a758f6c1cdc7b36dcc5"
STARTED = "39f53479d3a045ac8e11786248231fbf"
FAILED = "d9b373ed55a64feb8242e02dbe79a49c"
MAIN_EXITED = "98e322203f7a4ed290d09fe03c09fe15"
RESTARTED = "5eb03494b6584870a536b337290809b3"
CRASHED = "fc2e22bc6ee647b6b90729ab34a250b1"


# ── reading ─────────────────────────────────────────────────────────────────


def output(*command, timeout=30, codes=(0,)):
    done = subprocess.run(
        command, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=timeout
    )
    if done.returncode not in codes:
        raise RuntimeError((done.stderr.strip().splitlines() or [f"{command[0]} failed"])[-1])
    return done.stdout


def read_journal(days, fields, *messages):
    """Only the listed fields: the journal also holds command lines."""
    text = output(
        "journalctl", "--quiet", "--all", "--output=json", f"--since=-{days}days",
        f"--output-fields={','.join(['MESSAGE_ID', *fields])}",
        *[f"MESSAGE_ID={message}" for message in messages],
        codes=(0, 1),
    )
    return [json.loads(line) for line in text.splitlines()]


def unit_of(entry):
    return entry.get("USER_UNIT") or entry.get("UNIT") or ""


def read_starts():
    """How long each start took, oldest first: {unit: [(time, seconds)]}, and the
    full names. For a unit that does one job and ends (`oneshot`), that is the
    time of the job."""
    entries = read_journal(JOURNAL_DAYS, ["UNIT", "USER_UNIT", "JOB_ID", "JOB_RESULT", "_PID"], STARTING, STARTED)
    begun, found, raw = {}, defaultdict(list), set()
    for entry in entries:
        # Job numbers are unique for one systemd and one boot. This clock stands
        # still while the computer sleeps.
        key = (entry["_BOOT_ID"], entry.get("_PID"), entry.get("JOB_ID"), unit_of(entry))
        clock = int(entry["__MONOTONIC_TIMESTAMP"]) / 1e6
        if entry["MESSAGE_ID"] == STARTING:
            begun[key] = clock
        elif key in begun:
            when = int(entry["__REALTIME_TIMESTAMP"]) / 1e6
            found[unit_name(unit_of(entry))].append((when, clock - begun.pop(key)))
            raw.add(unit_of(entry))
    return dict(found), {unit for unit in raw if unit.endswith(".service")}


def read_failures():
    fields = ["UNIT", "USER_UNIT", "UNIT_RESULT", "EXIT_CODE", "EXIT_STATUS", "INVOCATION_ID", "USER_INVOCATION_ID"]
    return read_journal(LIMITS["failing_days"], fields, FAILED, MAIN_EXITED, RESTARTED)


def read_crashes():
    fields = ["COREDUMP_EXE", "COREDUMP_COMM", "COREDUMP_CGROUP"]
    return read_journal(LIMITS["failing_days"], fields, CRASHED)


def read_units(started):
    """Services of the system and of this account: the loaded ones, and those in
    `started`, as systemd forgets a job soon after it has ended."""
    wanted = "Id,Type,LoadState,ActiveState,MainPID,InactiveExitTimestampMonotonic,ActiveEnterTimestampMonotonic"
    found = {}
    for scope in ("system", "user"):
        for which in (["*", "--type=service"], sorted(started)):
            if not which:
                continue
            text = output("systemctl", f"--{scope}", "show", f"--property={wanted}", *which)
            for block in text.strip().split("\n\n"):
                unit = dict(line.partition("=")[::2] for line in block.splitlines())
                if unit.get("Id") and unit.get("LoadState") == "loaded":
                    found[scope, unit["Id"]] = {**unit, "scope": scope, "name": unit_name(unit["Id"])}
    return list(found.values())


def read_database(path):
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=10)
    try:
        return {
            table: db.execute(f"SELECT * FROM {table}").fetchall()
            for table in ("usage", "runs", "used", "installed", "samples")
        }
    finally:
        db.close()


def read_doctor():
    """What is broken right now. `doctor` ends with 1 when it found a failure."""
    [host] = json.loads(output("doctor", "--json", timeout=60, codes=(0, 1)))["hosts"]
    return judge_doctor(host["findings"])


def read_live(names):
    """Programs of every account that run now: name, age, pid. Ages include the
    time the computer slept. Executables of other accounts cannot be read, so
    those processes are missing unless this runs as root."""
    uptime = float(Path("/proc/uptime").read_text().split()[0])
    ticks = os.sysconf("SC_CLK_TCK")
    return [
        {"name": name, "pid": int(pid), "age": uptime - start / ticks}
        for pid, (start, _, name, _) in read_processes(names).items()
    ]


# ── judging ─────────────────────────────────────────────────────────────────


def stamp(seconds):
    return time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(seconds)) if seconds else None


def totals(usage, now, since, span):
    """{(kind, name): {cpu_hours, memory_gib, peak_gib, samples}} over a time."""
    found = defaultdict(lambda: [0, 0, 0, 0])
    for row_span, start, kind, name, cpu, memory, samples, peak in usage:
        if row_span == span and since <= start <= now:
            entry = found[kind, name]
            entry[0] += cpu
            entry[1] += memory
            entry[2] += samples
            entry[3] = max(entry[3], peak)
    return {
        key: {
            "cpu_hours": round(cpu / 3600, 3),
            # While it was running, not over the whole day.
            "memory_gib": round(memory / max(samples, 1) / 2**30, 2),
            "peak_gib": round(peak / 2**30, 2),
            "samples": samples,
        }
        for key, (cpu, memory, samples, peak) in found.items()
    }


def usual(usage, now):
    """The middle one of the earlier days, for who was there on three or more."""
    days = defaultdict(list)
    for span, start, kind, name, cpu, memory, samples, _ in usage:
        if span == "day" and start < now - 2 * DAY:
            days[kind, name].append((cpu / 3600, memory / max(samples, 1) / 2**30))
    return {
        key: tuple(round(median(values), 2) for values in zip(*found))
        for key, found in days.items()
        if len(found) >= 3
    }


def judge_heavy(usage, now, memory_total):
    normal, found = usual(usage, now), []
    for (kind, name), sums in totals(usage, now, now - DAY, "hour").items():
        if name == OTHER:
            continue
        cpu, memory = sums["cpu_hours"], sums["memory_gib"]
        before = normal.get((kind, name))
        reasons = []
        if cpu >= LIMITS["cpu_hours_per_day"]:
            reasons.append(f"{cpu} hours of CPU time in 24 hours")
        elif before and cpu >= LIMITS["cpu_hours_unusual"] and cpu >= LIMITS["times_usual"] * before[0]:
            reasons.append(f"{cpu} hours of CPU time in 24 hours, usually {before[0]}")
        # A program that was there for a moment only is no problem.
        if sums["samples"] * SAMPLE_MINUTES >= 60:
            if memory >= LIMITS["memory_share"] * memory_total:
                reasons.append(f"{memory} GiB of memory, {memory / memory_total:.0%} of all")
            elif before and memory >= LIMITS["memory_unusual_gib"] and memory >= 2 * before[1]:
                reasons.append(f"{memory} GiB of memory, usually {before[1]}")
        if reasons:
            found.append({"kind": kind, "name": name, "reasons": reasons, **sums})
    return sorted(found, key=lambda one: -one["cpu_hours"])


def types_of(units):
    return {unit["name"]: unit.get("Type") for unit in units}


def judge_slow_starts(starts, units):
    """Only services that are expected to stay; a job takes as long as it takes."""
    types, found = types_of(units), []
    for name, times in starts.items():
        # Not known: a unit that no longer exists.
        if types.get(name, "oneshot") == "oneshot":
            continue
        when, latest = times[-1]
        before = [seconds for _, seconds in times[:-1]]
        normal = median(before) if len(before) >= 3 else None
        slower = normal is not None and latest >= 5 and latest >= LIMITS["times_usual"] * normal
        if latest >= LIMITS["start_seconds"] or slower:
            found.append({
                "name": name,
                "seconds": round(latest, 1),
                "usual_seconds": None if normal is None else round(normal, 1),
                "last_start": stamp(when),
                "starts": len(times),
            })
    return sorted(found, key=lambda one: -one["seconds"])


def judge_long_jobs(starts, units, now, monotonic):
    """Jobs that take, or took in the last week, far longer than they used to."""
    types, found = types_of(units), []
    least = LIMITS["job_minutes"] * 60
    for unit in units:
        if unit.get("ActiveState") != "activating":
            continue
        age = monotonic - int(unit.get("InactiveExitTimestampMonotonic") or 0) / 1e6
        longest = max((seconds for _, seconds in starts.get(unit["name"], [])), default=0)
        if age >= max(least, LIMITS["times_usual"] * longest):
            found.append({
                "kind": "service", "name": unit["name"], "state": "running",
                "minutes": round(age / 60), "longest_before_minutes": round(longest / 60, 1),
            })
    for name, times in starts.items():
        when, latest = times[-1]
        before = [seconds for _, seconds in times[:-1]]
        if types.get(name) != "oneshot" or len(before) < 3 or when < now - 7 * DAY:
            continue
        if latest >= max(least, LIMITS["times_usual"] * max(before)):
            found.append({
                "kind": "service", "name": name, "state": "finished",
                "minutes": round(latest / 60), "longest_before_minutes": round(max(before) / 60, 1),
            })
    return found


def judge_long_processes(live, runs, main_pids):
    """A program that usually ends by itself and now does not. The main process
    of a service is meant to stay."""
    counts, longest = Counter(), defaultdict(float)
    for _, name, count, seconds in runs:
        counts[name] += count
        longest[name] = max(longest[name], seconds)
    found = {}
    for process in sorted(live, key=lambda one: -one["age"]):
        name, age = process["name"], process["age"]
        if process["pid"] in main_pids or counts[name] < 5:
            continue
        if age < max(LIMITS["process_hours"] * 3600, LIMITS["times_usual"] * longest[name]):
            continue
        entry = found.setdefault(name, {
            "kind": "program", "name": name, "state": "running", "minutes": round(age / 60),
            "longest_before_minutes": round(longest[name] / 60, 1), "pids": [],
        })
        entry["pids"].append(process["pid"])
    return list(found.values())


def judge_failures(entries):
    """Like `notify`: a service that answers a stop with 130 or 143 did not fail."""
    def invocation(entry):
        return entry.get("USER_INVOCATION_ID") or entry.get("INVOCATION_ID")

    stopped = {
        invocation(entry) for entry in entries
        if entry["MESSAGE_ID"] == MAIN_EXITED
        and entry.get("EXIT_CODE") == "exited" and entry.get("EXIT_STATUS") in ("130", "143")
    }
    found = {}
    for entry in entries:
        kind = {FAILED: "failures", RESTARTED: "restarts"}.get(entry["MESSAGE_ID"])
        if not kind or (invocation(entry) in stopped and invocation(entry)):
            continue
        one = found.setdefault(unit_name(unit_of(entry)), {"failures": 0, "restarts": 0, "result": None, "last": 0})
        one[kind] += 1
        one["result"] = entry.get("UNIT_RESULT") or one["result"]
        one["last"] = max(one["last"], int(entry["__REALTIME_TIMESTAMP"]) / 1e6)
    listed = [{"name": name, **one, "last": stamp(one["last"])} for name, one in found.items()]
    return sorted(listed, key=lambda one: -one["failures"] - one["restarts"])


def judge_doctor(findings):
    """Without the checks that quote command lines or paths of projects."""
    return [one for one in findings if one["level"] != "note" and one["check"] not in ("dev-servers", "worktrees")]


def judge_crashes(entries, names):
    found = {}
    for entry in entries:
        # Same as `crash-report`: agents crash unfinished things all the time.
        if AGENT_CGROUP in str(entry.get("COREDUMP_CGROUP")):
            continue
        unit = unit_name(str(entry.get("COREDUMP_CGROUP")).rpartition("/")[2])
        name = names.of_process(str(entry.get("COREDUMP_EXE")), str(entry.get("COREDUMP_COMM"))[:15], unit)
        one = found.setdefault(name, {"crashes": 0, "last": 0})
        one["crashes"] += 1
        one["last"] = max(one["last"], int(entry["__REALTIME_TIMESTAMP"]) / 1e6)
    listed = [{"name": name, **one, "last": stamp(one["last"])} for name, one in found.items()]
    return sorted(listed, key=lambda one: -one["crashes"])


def list_programs(packages, catalogue, used, installed, samples):
    """Every package somebody chose, with its last use. The rest came along with
    NixOS modules and cannot be removed by itself."""
    last_use = dict(used)
    first_seen = {package: first for package, first, _ in installed}
    found = {}
    for path, commands in packages.items():
        features = catalogue["packages"].get(path) or sorted(
            {catalogue["commands"][name] for name in commands if name in catalogue["commands"]})
        if not features:
            continue
        name = package_key(path)
        first = first_seen.get(name)
        times = [last_use[command] for command in commands if command in last_use]
        found[name] = {
            "package": name,
            "features": features,
            "last_used": max(times, default=None),
            # Nothing but a small script until somebody starts it.
            "on_demand": name.endswith("-on-demand"),
            # Days with at least one sample since the package is there. A day
            # is known by its first second, the package by its first sample.
            "watched_days": sum(day >= first - DAY for day, _ in samples) if first else 0,
        }
    return [found[name] for name in sorted(found)]


def judge_unused(programs, samples):
    ready = [one for one in programs if one["watched_days"] >= LIMITS["unused_days"]]
    unused = []
    for one in ready:
        last = one["last_used"]
        days = sum(day > last for day, _ in samples) if last else one["watched_days"]
        if days >= LIMITS["unused_days"] and not one["on_demand"]:
            unused.append({
                "package": one["package"], "features": one["features"],
                "last_used": stamp(last), "unused_days": days,
            })
    watched = max((one["watched_days"] for one in programs), default=0)
    return {
        "ready": watched >= LIMITS["unused_days"],
        "watched_days": watched,
        "needed_days": LIMITS["unused_days"],
        "programs": sorted(unused, key=lambda one: -one["unused_days"]),
    }


def list_services(units, starts, monotonic):
    found = []
    for unit in units:
        if unit.get("ActiveState") != "active" or not int(unit.get("MainPID") or 0):
            continue
        times = starts.get(unit["name"], [])
        since = int(unit.get("ActiveEnterTimestampMonotonic") or 0) / 1e6
        found.append({
            "name": unit["name"],
            "scope": unit["scope"],
            "running_hours": round((monotonic - since) / 3600, 1),
            "last_start_seconds": round(times[-1][1], 1) if times else None,
            f"starts_in_{JOURNAL_DAYS}_days": len(times),
        })
    return sorted(found, key=lambda one: (one["scope"], one["name"]))


# ── the report ──────────────────────────────────────────────────────────────


def memory_gib():
    return os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES") / 2**30


def report(database, catalogue):
    now, monotonic = time.time(), time.clock_gettime(time.CLOCK_MONOTONIC)
    notes = []

    def attempt(what, read, otherwise):
        try:
            return read()
        except Exception as error:  # One missing source must not hide the others.
            notes.append(f"{what} not read: {str(error) or type(error).__name__}")
            return otherwise

    empty = {table: [] for table in ("usage", "runs", "used", "installed", "samples")}
    history = attempt("history", lambda: read_database(database), empty)
    catalogue = attempt("catalogue", lambda: json.loads(Path(catalogue).read_text()), {"packages": {}, "commands": {}})
    packages = installed_packages()
    names = Names(packages)
    starts, started = attempt("service starts", read_starts, ({}, set()))
    units = attempt("services", lambda: read_units(started), [])
    failures = attempt("failures", read_failures, [])
    crashes = attempt("crashes", read_crashes, [])
    broken = attempt("doctor", read_doctor, [])
    live = attempt("processes", lambda: read_live(names), [])

    samples, usage = history["samples"], history["usage"]
    if samples and now - max((row[1] for row in usage), default=0) > 2 * 3600:
        notes.append("history is not up to date: systemctl status usage-history.service")
    programs = list_programs(packages, catalogue, history["used"], history["installed"], samples)
    main_pids = {int(unit.get("MainPID") or 0) for unit in units}
    top = [
        {"kind": kind, "name": name, **sums}
        for (kind, name), sums in totals(usage, now, now - DAY, "hour").items()
    ]

    def most(key):
        return sorted(top, key=lambda one: -one[key])[:15]

    return {
        "host": socket.gethostname(),
        "time": stamp(now),
        "history": {
            "since": stamp(min((day for day, _ in samples), default=None)),
            "days_with_data": len(samples),
            "sample_minutes": SAMPLE_MINUTES,
            "kept_days": KEEP_DAYS,
        },
        "limits": LIMITS,
        "long_running": judge_long_jobs(starts, units, now, monotonic)
        + judge_long_processes(live, history["runs"], main_pids),
        "slow_starts": judge_slow_starts(starts, units),
        "heavy": judge_heavy(usage, now, memory_gib()),
        "failing": {
            "now": broken,
            "services": judge_failures(failures),
            "crashes": judge_crashes(crashes, names),
        },
        "unused": judge_unused(programs, samples),
        "last_24_hours": {"most_cpu": most("cpu_hours"), "most_memory": most("memory_gib")},
        "services": list_services(units, starts, monotonic),
        "programs": [{**one, "last_used": stamp(one["last_used"])} for one in programs],
        "notes": notes,
    }


def render(result):
    history = result["history"]
    lines = [f"{result['host']}: {history['days_with_data']} days with data, since {history['since'] or 'never'}"]

    def section(title, entries, empty="nothing"):
        lines.extend(["", title])
        lines.extend([f"  {entry}" for entry in entries] or [f"  {empty}"])

    section("Running strangely long", [
        f"{one['name']} ({one['kind']}, {one['state']}): {one['minutes']} minutes,"
        f" longest before {one['longest_before_minutes']}"
        + (f", pid {' '.join(map(str, one['pids'][:5]))}" if "pids" in one else "")
        for one in result["long_running"]
    ])
    section("Slow to start", [
        f"{one['name']}: {one['seconds']} s"
        + (f", usually {one['usual_seconds']} s" if one["usual_seconds"] is not None else "")
        for one in result["slow_starts"]
    ])
    section("Using too much", [
        f"{one['name']} ({one['kind']}): {'; '.join(one['reasons'])}" for one in result["heavy"]
    ])
    failing = result["failing"]
    section(
        f"Failing (last {result['limits']['failing_days']} days)",
        [f"now: {one['text']}" for one in failing["now"]]
        + [
            f"{one['name']}: {one['failures']} failures, {one['restarts']} restarts, last {one['last']}"
            for one in failing["services"]
        ]
        + [f"{one['name']}: {one['crashes']} crashes, last {one['last']}" for one in failing["crashes"]],
    )
    unused = result["unused"]
    section(
        "Not used for a long time",
        [
            f"{one['package']} ({', '.join(one['features'])}): "
            + (f"last used {one['last_used'][:10]}" if one["last_used"] else f"not seen in {one['unused_days']} days")
            for one in unused["programs"]
        ],
        "nothing" if unused["ready"]
        else f"not known yet: {unused['watched_days']} of {unused['needed_days']} days watched",
    )
    lines.extend(["", *[f"note: {note}" for note in result["notes"]]] if result["notes"] else [])
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(
        prog="usage-history",
        description="What runs strangely long, uses too much, fails, or is no longer used. Changes nothing.",
        epilog="The data is private: names of programs and times. Keep it out of issues, commits and pull requests.",
    )
    parser.add_argument("--json", action="store_true", help="print everything as JSON, for agents and scripts")
    options = parser.parse_args()
    result = report(DATABASE, CATALOGUE)
    print(json.dumps(result, indent=2) if options.json else render(result))
    return 0

