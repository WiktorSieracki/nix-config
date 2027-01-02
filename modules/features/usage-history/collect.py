"""Adds one sample to the history: run by a timer, as root, without a network.

Three sources, all counted by the kernel anyway: cgroups (services and apps),
/proc (programs that run now) and the process accounting file (programs that
have ended since the last sample). What is written down are names, times and
amounts. Command lines, window titles and environments are never opened.
"""

import json
import os
import re
import sqlite3
import struct
import sys
import time
from collections import defaultdict
from datetime import datetime
from pathlib import Path

from program_names import SHARED_BINARY, program_name

HOUR_DAYS = 14
KEEP_DAYS = 180
DAY = 86400
OTHER = "(other)"

# struct acct_v3 in linux/acct.h; times in 1/100 s whatever the kernel's HZ is.
RECORD = struct.Struct("<BBHIIIIIIf8H16s")
ACCT_HZ = 100
FORKED_ONLY = 1  # AFORK: never started a program of its own

SCHEMA = """
CREATE TABLE IF NOT EXISTS usage (
    span TEXT, start INTEGER, kind TEXT, name TEXT,
    cpu REAL, memory REAL, samples INTEGER, peak INTEGER,
    PRIMARY KEY (span, start, kind, name)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS runs (
    day INTEGER, name TEXT, count INTEGER, longest REAL,
    PRIMARY KEY (day, name)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS used (name TEXT PRIMARY KEY, last INTEGER) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS installed (package TEXT PRIMARY KEY, first INTEGER, last INTEGER) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS samples (day INTEGER PRIMARY KEY, count INTEGER);
"""


# ── names ───────────────────────────────────────────────────────────────────


def unit_name(raw):
    """Without the parts that change with every start or name a person's things:
    `app-niri-firefox-4640.scope` → app-firefox, `getty@tty1.service` → getty@."""
    name = re.sub(r"\\x([0-9a-f]{2})", lambda found: chr(int(found[1], 16)), raw)
    name, _, kind = name.rpartition(".")
    name = re.sub(r"^dbus-:[\d.]+-", "dbus-", name)
    name = re.sub(r"@.*$", "" if name.startswith(("app-", "dbus-")) else "@", name)
    name = re.sub(r"^app-niri-", "app-", name)
    name = re.sub(r"^app-[a-z0-9]{32}-", "app-", name)
    # docker-<64 hex digits>, t3code-claude-7ea60e9b, run-p8637-i8638, session-3
    name = re.sub(r"-r?(?=[0-9a-f]*\d)[0-9a-f]{8,}(?=-|$)", "", name)
    name = re.sub(r"(-[pi]?\d+)+$", "", name)
    return name if kind == "scope" else f"{name}.{kind}"


def store_link(path):
    """Where a command in a profile comes from, without following links inside
    the package: a wrapper package must not turn into the one it wraps."""
    for _ in range(5):
        if not os.path.islink(path):
            path = os.path.join(os.path.realpath(os.path.dirname(path)), os.path.basename(path))
            break
        path = os.path.join(os.path.dirname(path), os.readlink(path))
        if not re.search(r"^/nix/store/[^/]*-(system-path|home-manager-path|user-environment)/", path):
            break
    return path


def installed_packages(profiles=None):
    """Store path of each package with commands → the names it can be seen under."""
    if profiles is None:
        profiles = [Path("/run/current-system/sw"), *Path("/etc/profiles/per-user").glob("*")]
    packages = defaultdict(set)
    for profile in profiles:
        for directory, ending in (("bin", ""), ("share/applications", ".desktop")):
            try:
                entries = os.listdir(profile / directory)
            except OSError:
                continue
            for entry in entries:
                target = store_link(str(profile / directory / entry))
                found = re.match(r"/nix/store/[^/]+", target)
                # An entry of its own, without a command, belongs to a program
                # that is already there.
                if found and entry.endswith(ending) and (directory == "bin" or found[0] in packages):
                    name = entry.removesuffix(ending)
                    packages[found[0]].add(program_name(name, ""))
    return packages


class Names:
    """Which names may be written down: those of installed programs."""

    def __init__(self, packages):
        names = sorted({name for found in packages.values() for name in found})
        self.installed = set(names)
        self.by_comm = {f".{name}-wrapped"[:15]: name for name in names}
        self.by_comm.update({name[:15]: name for name in names})
        self.by_app = {name.lower(): name for name in names}

    def of_comm(self, comm):
        return self.by_comm.get(comm)

    def of_unit(self, unit):
        """The program an app or a service is named after."""
        name = unit.removesuffix(".service").removeprefix("app-").lower()
        return self.by_app.get(name) or self.by_app.get(name.rpartition(".")[2])

    def of_process(self, exe, comm, unit):
        """The file's name is trusted when it comes from the store: a process can
        call itself anything, and a file at home is nobody's business."""
        known = self.of_comm(comm)
        if not exe.startswith("/nix/store/"):
            return known or OTHER
        name = program_name(exe, "")
        if not SHARED_BINARY.fullmatch(name):
            return name
        if name == "electron":
            return self.of_unit(unit) or name
        return known or name


# ── sources ─────────────────────────────────────────────────────────────────


def read_cgroups(root="/sys/fs/cgroup"):
    """(path, unit, CPU seconds, memory) of every running service and scope.
    Memory without the file cache, which the kernel takes back when needed."""
    found = []
    for path, directories, _ in os.walk(root):
        unit = os.path.basename(path)
        if not unit.endswith((".service", ".scope")):
            continue
        if unit.startswith("user@"):
            continue  # Look at the services inside.
        directories.clear()
        try:
            cpu = re.search(r"^usage_usec (\d+)", Path(path, "cpu.stat").read_text(), re.M)
            stat = dict(line.split() for line in Path(path, "memory.stat").read_text().splitlines())
        except OSError:
            continue  # Gone in the meantime.
        memory = int(stat.get("anon", 0)) + int(stat.get("shmem", 0))
        found.append((path.removeprefix(root), unit_name(unit), int(cpu[1]) / 1e6 if cpu else 0, memory))
    return found


def unit_of_process(directory):
    """The innermost service or scope the process belongs to."""
    parts = (directory / "cgroup").read_text().strip().split("/")
    units = [part for part in parts if part.endswith((".service", ".scope"))]
    return unit_name(units[-1]) if units else ""


def read_processes(names, proc="/proc"):
    """{pid: (start, CPU seconds, name, memory)}. Memory is what belongs to the
    process alone; shared libraries would count once per process."""
    ticks, page = os.sysconf("SC_CLK_TCK"), os.sysconf("SC_PAGE_SIZE")
    found = {}
    for entry in os.listdir(proc):
        if not entry.isdigit():
            continue
        directory = Path(proc, entry)
        try:
            # Kernel threads have no executable and end here.
            exe = os.readlink(directory / "exe").removesuffix(" (deleted)")
            # The name in parentheses may hold spaces and parentheses.
            head, _, tail = (directory / "stat").read_text(errors="replace").rpartition(")")
            fields = tail.split()
            _, resident, shared, *_ = (directory / "statm").read_text().split()
            unit = unit_of_process(directory) if exe.endswith("/electron") else ""
        except OSError:
            continue
        name = names.of_process(exe, head.partition("(")[2], unit)
        cpu = (int(fields[11]) + int(fields[12])) / ticks
        found[entry] = (int(fields[19]), cpu, name, max(0, int(resident) - int(shared)) * page)
    return found


def comp(value):
    """comp_t: 13 bits of number, 3 bits of exponent to the base of 8."""
    return (value & 0x1FFF) << (3 * (value >> 13))


def parse_accounting(data):
    """Finished processes. Build users of Nix and containers are left out: what
    they run was not started by anybody here, and the service they belong to is
    counted as a whole."""
    found = []
    usable = len(data) - len(data) % RECORD.size
    for fields in RECORD.iter_unpack(data[:usable]):
        flag, version, uid, pid, began, elapsed = (fields[i] for i in (0, 1, 4, 6, 8, 9))
        if version & 0x7F != 3 or 30000 <= uid < 61184 or uid > 65535:
            continue
        found.append({
            "pid": str(pid),
            "comm": fields[18].split(b"\0")[0].decode(errors="replace"),
            "cpu": (comp(fields[10]) + comp(fields[11])) / ACCT_HZ,
            "elapsed": elapsed / ACCT_HZ,
            "end": began + elapsed / ACCT_HZ,
            "started": not flag & FORKED_ONLY,
        })
    return found


def take_accounting(path, offset):
    """New records, and the offset for the next time. The kernel appends, so an
    emptied file simply starts again."""
    try:
        with open(path, "r+b") as file:
            if os.fstat(file.fileno()).st_size < offset:
                offset = 0
            file.seek(offset)
            data = file.read()
            offset += len(data)
            if offset > 2**20:
                file.truncate(0)
                offset = 0
    except FileNotFoundError:
        return [], 0
    return parse_accounting(data), offset


# ── adding up ───────────────────────────────────────────────────────────────


def difference(now, before):
    """A counter since the last sample. It starts at 0 when the thing was
    started in between."""
    return now - before if now >= before else now


def add_up(previous, cgroups, processes, ended, names):
    """→ ({(kind, name): [cpu, memory or None]}, {name: [runs, longest]}, {name: last use}).
    Without a previous sample there is no telling when the counted time was
    spent, so only memory counts."""
    usage = defaultdict(lambda: [0.0, None])
    runs, used = {}, {}
    first = previous is None
    previous = previous or {"cgroups": {}, "processes": {}}

    def count(kind, name, cpu, memory=None):
        entry = usage[kind, name]
        entry[0] += 0 if first else cpu
        if memory is not None:
            entry[1] = (entry[1] or 0) + memory

    for path, unit, cpu, memory in cgroups:
        count("service", unit, difference(cpu, previous["cgroups"].get(path, 0)), memory)
        if name := names.of_unit(unit):
            used[name] = None
    for pid, (start, cpu, name, memory) in processes.items():
        old = previous["processes"].get(pid)
        before = old[1] if old and old[0] == start else 0
        count("program", name, difference(cpu, before), memory)
        used[name] = None
    for record in ended:
        # Also in `processes` when it ended while this sample was taken.
        old = processes.get(record["pid"]) or previous["processes"].get(record["pid"])
        known = names.of_comm(record["comm"])
        # The last sample knew the executable, which says more than 15 letters.
        name = old[2] if old else known or OTHER
        # Large numbers are rounded down in the record, hence the max.
        count("program", name, max(0, record["cpu"] - (old[1] if old else 0)))
        if known and record["started"]:
            total, longest = runs.get(known, (0, 0))
            runs[known] = (total + 1, max(longest, record["elapsed"]))
            if used.get(known, 0) is not None:
                used[known] = max(used.get(known, 0), int(record["end"]))
    return usage, runs, {name: last for name, last in used.items() if name in names.installed}


def store(db, now, usage, runs, used, packages):
    local = datetime.fromtimestamp(now)
    hour = int(local.replace(minute=0, second=0, microsecond=0).timestamp())
    day = int(local.replace(hour=0, minute=0, second=0, microsecond=0).timestamp())
    with db:
        for span, start in (("hour", hour), ("day", day)):
            db.executemany(
                "INSERT INTO usage VALUES (?,?,?,?,?,?,?,?) ON CONFLICT DO UPDATE SET"
                " cpu = cpu + excluded.cpu, memory = memory + excluded.memory,"
                " samples = samples + excluded.samples, peak = max(peak, excluded.peak)",
                [
                    (span, start, kind, name, cpu, memory or 0, int(memory is not None), memory or 0)
                    for (kind, name), (cpu, memory) in usage.items()
                    # Hundreds of small commands that only ran for a moment.
                    if memory is not None or cpu >= 1
                ],
            )
        db.executemany(
            "INSERT INTO runs VALUES (?,?,?,?) ON CONFLICT DO UPDATE SET"
            " count = count + excluded.count, longest = max(longest, excluded.longest)",
            [(day, name, total, longest) for name, (total, longest) in runs.items()],
        )
        db.executemany(
            "INSERT INTO used VALUES (?,?) ON CONFLICT DO UPDATE SET last = max(last, excluded.last)",
            [(name, int(now) if last is None else last) for name, last in used.items()],
        )
        db.executemany(
            "INSERT INTO installed VALUES (?,?,?) ON CONFLICT DO UPDATE SET last = excluded.last",
            [(package, int(now), int(now)) for package in packages],
        )
        db.execute("INSERT INTO samples VALUES (?,1) ON CONFLICT DO UPDATE SET count = count + 1", (day,))
        # What is too old goes, from the file as well (secure_delete).
        db.execute("DELETE FROM usage WHERE span = 'hour' AND start < ?", (now - HOUR_DAYS * DAY,))
        oldest = now - KEEP_DAYS * DAY
        db.execute("DELETE FROM usage WHERE start < ?", (oldest,))
        db.execute("DELETE FROM runs WHERE day < ?", (oldest,))
        db.execute("DELETE FROM samples WHERE day < ?", (oldest,))
        db.execute("DELETE FROM used WHERE last < ?", (oldest,))
        # Once removed, a package starts afresh when it comes back.
        db.execute("DELETE FROM installed WHERE last < ?", (now - DAY,))


def open_database(path):
    db = sqlite3.connect(path)
    db.execute("PRAGMA secure_delete = ON")
    db.executescript(SCHEMA)
    return db


def package_key(path):
    """Without hash and version: an update is still the same program."""
    return re.sub(r"-\d.*$", "", path.partition("-")[2])


def main(state_directory, runtime_directory):
    state_file = Path(runtime_directory, "state.json")
    try:
        state = json.loads(state_file.read_text())
    except (OSError, ValueError):
        state = {}
    now = time.time()
    packages = installed_packages()
    names = Names(packages)
    processes = read_processes(names)
    cgroups = read_cgroups()
    # After /proc: who ends in between is in both, and add_up knows.
    ended, offset = take_accounting(Path(runtime_directory, "accounting"), state.get("offset", 0))

    db = open_database(Path(state_directory, "history.db"))
    store(
        db, now, *add_up(state.get("previous"), cgroups, processes, ended, names),
        {package_key(path) for path in packages},
    )
    db.close()
    new = state_file.with_suffix(".new")
    new.write_text(json.dumps({
        "offset": offset,
        "previous": {
            "cgroups": {path: cpu for path, _, cpu, _ in cgroups},
            "processes": {pid: process[:3] for pid, process in processes.items()},
        },
    }))
    new.replace(state_file)

