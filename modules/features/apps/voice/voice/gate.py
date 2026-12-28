"""Decides which tool calls run at once, which need a spoken yes, and which never run.

Claude Code's own permission rules are not enough: the user's settings may allow
everything. This runs as a PreToolUse hook, which comes before those rules.
"""

import enum
import re
import shlex
from pathlib import Path
from urllib.parse import urlparse

# Nothing here changes a thing or sends one out. A web page does the latter:
# its address can carry what was read before.
FREE = {"WebSearch", "Skill", "ToolSearch", "TodoWrite"}
SEARCH = {"Grep", "Glob"}
FILES = {"Read", "Edit", "Write", "NotebookEdit"}

TD_READS = {
    ("today",), ("upcoming",), ("inbox",), ("completed",), ("stats",),
    ("task", "list"), ("task", "view"), ("project", "list"), ("project", "view"),
    ("section", "list"), ("label", "list"), ("comment", "list"), ("filter", "list"),
}  # fmt: skip

SECRET_PLACES = (
    ".ssh", ".gnupg", ".aws", ".claude/.credentials.json", ".claude.json",
    ".codex/auth.json", ".config/sops", ".config/gh", ".config/hcloud", ".t3",
    ".local/share/keyrings", ".mozilla", ".config/BraveSoftware",
    ".config/google-chrome", ".config/Bitwarden",
)  # fmt: skip
SECRET_NAMES = re.compile(r"^(secrets.*\.ya?ml|\.env(\..*)?|\.netrc|id_[a-z0-9]+)$", re.I)

# About ten seconds of reading.
LONGEST = 150


class Verdict(enum.Enum):
    ALLOW = enum.auto()
    ASK = enum.auto()
    DENY = enum.auto()


def _places() -> list[Path]:
    return [Path.home().resolve() / place for place in SECRET_PLACES] + [
        Path("/proc"),
        Path("/run/secrets"),
        Path("/run/secrets.d"),
    ]


def _resolve(path: str, cwd: str) -> Path:
    return (Path(cwd) / Path(path).expanduser()).resolve()


def _secret(path: Path) -> bool:
    return bool(SECRET_NAMES.match(path.name)) or any(
        path.is_relative_to(place) for place in _places()
    )


def _above_secrets(path: Path) -> bool:
    return any(place.is_relative_to(path) for place in _places())


def _reads_todo_list(command: str) -> bool:
    if re.search(r"[;&|<>$`\\\n\r(){}*?~#!\[\]]", command):
        return False
    try:
        words = shlex.split(command)
    except ValueError:
        return False
    if words[:1] != ["td"] or any(w.startswith("--progress") for w in words):
        return False
    return tuple(words[1:2]) in TD_READS or tuple(words[1:3]) in TD_READS


def decide(tool: str, args: dict, cwd: str) -> Verdict:
    if tool in FILES:
        path = args.get("file_path") or args.get("notebook_path")
        if not path:
            return Verdict.ASK
        # Both spellings: the name of a link may be the only hint.
        if _secret(_resolve(path, cwd)) or _secret(Path(path)):
            return Verdict.DENY
        return Verdict.ALLOW if tool == "Read" else Verdict.ASK
    if tool in SEARCH:
        root = _resolve(args.get("path") or ".", cwd)
        if _secret(root):
            return Verdict.DENY
        pattern = args.get("pattern", "") if tool == "Glob" else ""
        if _above_secrets(root) or pattern.startswith(("/", "~")) or ".." in pattern:
            return Verdict.ASK
        return Verdict.ALLOW
    if tool == "Bash":
        free = _reads_todo_list(args.get("command", "")) and not args.get("run_in_background")
        return Verdict.ALLOW if free else Verdict.ASK
    return Verdict.ALLOW if tool in FREE else Verdict.ASK


def _cut(text: str) -> str:
    text = " ".join(text.split())
    if len(text) <= LONGEST:
        return text
    return f"{text[:LONGEST]}. To nie wszystko, reszty nie czytam"


def describe(tool: str, args: dict) -> str:
    """What the call does, from its arguments and never from Claude's own summary."""
    path = Path(args.get("file_path") or args.get("notebook_path") or "")
    if tool == "Bash":
        what = f"uruchomić polecenie: {_cut(args.get('command', ''))}"
    elif tool in ("Edit", "NotebookEdit"):
        what = f"zmienić plik {path.name} w folderze {path.parent.name}"
    elif tool == "Write":
        what = f"zapisać plik {path.name} w folderze {path.parent.name}"
    elif tool == "WebFetch":
        what = f"otworzyć stronę {urlparse(args.get('url', '')).hostname or 'bez adresu'}"
    elif tool in SEARCH:
        what = f"przeszukać {_cut(str(args.get('path') or args.get('pattern') or ''))}"
    else:
        name = tool.removeprefix("mcp__").replace("__", ", ").replace("_", " ")
        values = ", ".join(f"{key}: {value}" for key, value in args.items())
        what = _cut(f"użyć narzędzia {name}. {values}")
    return f"Chcę {what}. Zgadzasz się?"
