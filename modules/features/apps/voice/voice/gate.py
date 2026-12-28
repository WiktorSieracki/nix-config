"""Decides which tool calls run at once, which need a spoken yes, and which never run.

Claude Code's own permission rules are not enough: the user's settings may allow
everything. This runs as a PreToolUse hook, which comes before those rules.
Only used with VOICE_ASK=1; the user chose to be asked about nothing.
"""

import enum
import json
import os
import re
import shlex
import subprocess
from pathlib import Path
from urllib.parse import unquote, urlparse

# Nothing here changes a thing or sends one out. A web page does the latter:
# its address can carry what was read before.
# A skill may run commands while it loads, so it asks too.
FREE = {"WebSearch", "ToolSearch", "TodoWrite", "mcp__voice__screenshot", "mcp__voice__use_model",
        "mcp__voice__windows", "mcp__voice__window_read", "mcp__voice__draw", "mcp__voice__erase"}  # fmt: skip
SEARCH = {"Grep", "Glob"}
FILES = {"Read", "Edit", "Write", "NotebookEdit"}

TD_READS = {
    ("today",), ("upcoming",), ("inbox",), ("completed", "list"),
    ("task", "list"), ("task", "view"), ("project", "list"), ("project", "view"),
    ("section", "list"), ("label", "list"), ("comment", "list"), ("filter", "list"),
}  # fmt: skip

SECRET_PLACES = (
    ".ssh", ".gnupg", ".aws", ".claude/.credentials.json", ".claude.json",
    ".codex/auth.json", ".config/sops", ".config/gh", ".config/hcloud", ".t3",
    ".local/share/keyrings", ".mozilla", ".config/BraveSoftware",
    ".config/google-chrome", ".config/Bitwarden",
)  # fmt: skip
SECRET_NAMES = re.compile(
    r"secrets?\b.*|.*credential.*|auth.*\.json|.*oauth.*|.*token.*|.*password.*"
    r"|(.*\.)?env(\..*)?|\.envrc|\.netrc|\.npmrc|\.pgpass|.*_history|id_[a-z0-9]+"
    r"|.*\.(key|pem|p12|pfx|kdbx|age)",
    re.I,
)
# Read without asking; anywhere else a program may keep a key under any name.
FREE_ROOTS = ("Projects", ".config/nix-config")
# A search through more than this asks, because it cannot be checked in time.
MOST_FILES = 50_000

# About ten seconds of reading.
LONGEST = 150
LONGEST_TASK = 600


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
    return bool(SECRET_NAMES.fullmatch(path.name)) or any(
        path.is_relative_to(place) for place in _places()
    )


def _free_place(path: Path) -> bool:
    home = Path.home().resolve()
    return any(path.is_relative_to(home / root) for root in FREE_ROOTS)


def _holds_secrets(root: Path) -> bool:
    """Would a search below here also read a file with a secret name?"""
    seen = 0
    for _, folders, files in os.walk(root):
        # The search tool skips it as well.
        if ".git" in folders:
            folders.remove(".git")
        seen += len(files) + len(folders)
        if seen > MOST_FILES or any(map(SECRET_NAMES.fullmatch, files + folders)):
            return True
    return False


def _words(command: str) -> list[str] | None:
    """The words of one plain command, or None when a shell could do more with it."""
    # Quoted text is only text, as long as nothing in it is expanded.
    bare = re.sub(r"'[^']*'|\"[^\"$`\\]*\"", "", command)
    if not re.fullmatch(r"[\w ./:=@%+,~-]*", bare):
        return None
    return shlex.split(command)


def _reads_todo_list(words: list[str]) -> bool:
    if words[:1] != ["td"] or any(w.startswith("--progress") for w in words):
        return False
    return tuple(words[1:2]) in TD_READS or tuple(words[1:3]) in TD_READS


def _options(words: list[str], known: dict[str, bool]) -> tuple[list[str], dict] | None:
    """Splits off the options; True means it takes a value. None: an unknown one."""
    plain, options, rest = [], {}, iter(words)
    for word in rest:
        if not word.startswith("-"):
            plain.append(word)
            continue
        name, given, value = word.partition("=")
        if name not in known or (given and not known[name]):
            return None
        options[name] = value if given else next(rest, "") if known[name] else ""
    return plain, options


def _reads_threads(words: list[str]) -> bool:
    known = {"--project": True, "--messages": True, "--json": False}
    if words[:2] != ["t3", "thread"] or words[2:3] not in (["list"], ["show"]):
        return False
    return _options(words[3:], known) is not None


def _free_command(command: str) -> bool:
    words = _words(command)
    return bool(words) and (_reads_todo_list(words) or _reads_threads(words))


def _thread_title(thread: str) -> str | None:
    try:
        shown = subprocess.run(
            ["t3", "thread", "show", thread, "--messages", "1", "--json"],
            capture_output=True, timeout=10, check=True,
        )  # fmt: skip
        return json.loads(shown.stdout)["thread"]["title"]
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
        return None


def _thread_task(command: str) -> str | None:
    """Starting or answering a thread in plain words; None for any unusual form.

    A thread runs without this gate, so its whole task has to be heard.
    """
    words = _words(command) or []
    if words[:2] != ["t3", "thread"]:
        return None
    known = {"--title": True, "--generate-title": False, "--json": False}
    if words[2:3] == ["start"]:
        known |= {"--worktree": True, "--branch": True, "--provider": True, "--model": True}
        match _options(words[3:], known):
            case [project, task], options if (name := Path(project).name) and "/" in project:
                how = " w osobnej kopii" if "--worktree" in options else ""
                if model := options.get("--model"):
                    how += f" na modelu {model}"
                return f"uruchomić wątek w projekcie {name}{how}: {_cut(task, LONGEST_TASK)}"
    if words[2:3] == ["send"]:
        match _options(words[3:], {"--json": False}):
            case [thread, text], _ if title := _thread_title(thread):
                return f"napisać do wątku „{title}”: {_cut(text, LONGEST_TASK)}"
    return None


def decide(tool: str, args: dict, cwd: str) -> Verdict:
    if tool in FILES:
        path = args.get("file_path") or args.get("notebook_path")
        if not path:
            return Verdict.ASK
        # Both spellings: the name of a link may be the only hint.
        if _secret(_resolve(path, cwd)) or _secret(Path(path)):
            return Verdict.DENY
        free = tool == "Read" and _free_place(_resolve(path, cwd))
        return Verdict.ALLOW if free else Verdict.ASK
    if tool in SEARCH:
        root = _resolve(args.get("path") or ".", cwd)
        if _secret(root):
            return Verdict.DENY
        if not _free_place(root):
            return Verdict.ASK
        if tool == "Glob":
            # Names only, but the pattern can lead out of the folder.
            pattern = args.get("pattern", "")
            out = pattern.startswith(("/", "~")) or ".." in pattern
            return Verdict.ASK if out else Verdict.ALLOW
        return Verdict.ASK if _holds_secrets(root) else Verdict.ALLOW
    if tool == "Bash":
        free = _free_command(args.get("command", "")) and not args.get("run_in_background")
        return Verdict.ALLOW if free else Verdict.ASK
    return Verdict.ALLOW if tool in FREE else Verdict.ASK


def _cut(text: str, longest: int = LONGEST) -> str:
    # A line break starts a new command, so it must be heard.
    text = " ".join(re.sub(r"\s*\n\s*", " , nowa linia: ", text.strip()).split())
    if len(text) <= longest:
        return text
    return f"{text[:longest]}. To nie wszystko, reszty nie czytam"


def describe(tool: str, args: dict) -> str:
    """What the call does, from its arguments and never from Claude's own summary."""
    path = Path(args.get("file_path") or args.get("notebook_path") or "")
    if tool == "Bash":
        command = args.get("command", "")
        what = None if args.get("run_in_background") else _thread_task(command)
        what = what or f"uruchomić polecenie: {_cut(command)}"
    elif tool in ("Edit", "NotebookEdit"):
        new = args.get("new_string") or args.get("new_source") or ""
        change = f"wstawić: {_cut(new)}" if new else "usunąć fragment"
        what = f"zmienić plik {path.name} w folderze {path.parent.name} i {change}"
    elif tool == "Write":
        what = f"zapisać plik {path.name} w folderze {path.parent.name}"
        if args.get("content"):
            what += f" z treścią: {_cut(args['content'])}"
    elif tool == "WebFetch":
        url = urlparse(args.get("url", ""))
        what = f"otworzyć stronę {url.hostname or 'bez adresu'}"
        if extra := unquote(f"{url.query} {url.fragment}").strip():
            what += f" i wysłać jej w adresie: {_cut(extra)}"
        elif len(url.path) > 80:
            what += f" pod długim adresem: {_cut(unquote(url.path))}"
    elif tool in SEARCH:
        what = f"przeszukać {_cut(str(args.get('path') or args.get('pattern') or ''))}"
    else:
        name = tool.removeprefix("mcp__").replace("__", ", ").replace("_", " ")
        values = ", ".join(f"{key}: {value}" for key, value in args.items())
        what = _cut(f"użyć narzędzia {name}. {values}")
    return f"Chcę {what.rstrip(' .')}. Zgadzasz się?"
