"""What a process is called, for a person. Used by `crash-report` and `usage-history`."""

import os
import re

# One file that runs many programs; the process name says which one it was.
SHARED_BINARY = re.compile(r"coreutils|busybox|bash|node|electron|java|python[\d.]*")
# Programs agents start while testing crash on purpose or in unfinished setups.
AGENT_CGROUP = "/app-t3code-agents"


def program_name(exe, comm):
    """`.spotify-wrapped` and `spotify` are the same program to a person."""
    name = os.path.basename(exe) or comm
    name = re.sub(r"^\.(.+?)-wrapped_*$", r"\1", name)
    if comm and SHARED_BINARY.fullmatch(name):
        return comm
    return name or "unknown"


def package_name(exe):
    """/nix/store/<hash>-todoist-electron-9.20.0-extracted/… → todoist-electron"""
    found = re.match(r"/nix/store/[a-z0-9]{32}-([^/]+)", exe)
    return re.sub(r"-\d.*$", "", found[1]) if found else ""
