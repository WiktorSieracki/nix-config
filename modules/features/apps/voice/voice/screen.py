"""The user's screen, mouse and keyboard, for Claude."""

import asyncio
import json
import os
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from .pointer import Pointer

# A monitor that is asleep may never deliver a picture.
SECONDS = 10
# Claude shrinks what is larger, and then its positions are off.
MOST_PIXELS = 1_170_000
LONGEST_EDGE = 1560

MODIFIERS = {"ctrl": "ctrl", "control": "ctrl", "shift": "shift", "alt": "alt", "altgr": "altgr"}
KEYS = {
    "enter": "Return", "return": "Return", "esc": "Escape", "escape": "Escape", "tab": "Tab",
    "space": "space", "backspace": "BackSpace", "delete": "Delete", "insert": "Insert",
    "up": "Up", "down": "Down", "left": "Left", "right": "Right", "home": "Home", "end": "End",
    "pageup": "Prior", "pagedown": "Next", "plus": "plus", "minus": "minus", "-": "minus", "menu": "Menu",
    **{f"f{n}": f"F{n}" for n in range(1, 13)},
}  # fmt: skip


@dataclass(frozen=True)
class Monitor:
    name: str
    # "left", "right" …, the way the user speaks of it.
    side: str
    in_use: bool
    # The size of its picture, which is what positions refer to.
    width: int
    height: int
    scale: float
    # Its place on the desktop, as shares of the whole: left, top, width, height.
    place: tuple[float, float, float, float] = (0, 0, 1, 1)

    def on_desktop(self, x: int, y: int) -> tuple[float, float]:
        """The middle of a pixel of the picture."""
        if not (0 <= x < self.width and 0 <= y < self.height):
            raise ValueError(f"{x},{y} is outside the {self.width} by {self.height} picture")
        left, top, width, height = self.place
        return left + (x + 0.5) / self.width * width, top + (y + 0.5) / self.height * height


async def _run(*command: str, env: dict | None = None, seconds: float = 0) -> bytes:
    process = await asyncio.create_subprocess_exec(
        *command,
        env=env,
        stdin=asyncio.subprocess.DEVNULL,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
    )
    try:
        out, err = await asyncio.wait_for(process.communicate(), seconds or SECONDS)
    except TimeoutError:
        process.kill()
        await process.wait()
        raise OSError(f"{command[0]} did not answer") from None
    if process.returncode:
        raise OSError(err.decode(errors="replace").strip()[:300] or f"{command[0]} failed")
    return out


async def session() -> dict[str, str]:
    """How to reach the desktop. The service starts before it, so its own variables are too old."""
    lines = (await _run("systemctl", "--user", "show-environment")).decode().splitlines()
    now = dict(line.split("=", 1) for line in lines if "=" in line)
    names = ("WAYLAND_DISPLAY", "NIRI_SOCKET")
    return {name: now[name] for name in names if name in now}


async def _session() -> dict[str, str]:
    return {**os.environ, **await session()}


def _sides(count: int) -> list[str]:
    return {1: ["only"], 2: ["left", "right"], 3: ["left", "middle", "right"]}.get(
        count, [f"number {n}" for n in range(1, count + 1)]
    )


async def monitors() -> list[Monitor]:
    """From left to right."""
    env = await _session()
    outputs = json.loads(await _run("niri", "msg", "-j", "outputs", env=env))
    in_use = json.loads(await _run("niri", "msg", "-j", "focused-output", env=env)) or {}
    lit = [(o["name"], o["logical"]) for o in outputs.values() if o.get("logical")]
    lit.sort(key=lambda o: (o[1]["x"], o[1]["y"]))
    if not lit:
        raise OSError("no monitor is on")
    left, top = (min(at[k] for _, at in lit) for k in ("x", "y"))
    wide = max(at["x"] + at["width"] for _, at in lit) - left
    high = max(at["y"] + at["height"] for _, at in lit) - top
    found = []
    for (name, at), side in zip(lit, _sides(len(lit)), strict=True):
        width, height = at["width"], at["height"]
        scale = min(1, LONGEST_EDGE / max(width, height), (MOST_PIXELS / (width * height)) ** 0.5)
        size = int(width * scale), int(height * scale)
        place = (at["x"] - left) / wide, (at["y"] - top) / high, width / wide, height / high
        found.append(Monitor(name, side, name == in_use.get("name"), *size, scale, place))
    return found


async def choose(which: str = "") -> Monitor:
    """By name or side; without one, the monitor in use."""
    known = await monitors()
    for monitor in known:
        if which in (monitor.name, monitor.side) or (not which and monitor.in_use):
            return monitor
    if not which:
        return known[0]
    raise ValueError(f"no monitor {which}; there are {', '.join(f'{m.name} ({m.side})' for m in known)}")


async def picture(monitor: Monitor) -> bytes:
    """A JPEG: a PNG of a game takes megabytes, and Claude has to wait for them."""
    look = ("-t", "jpeg", "-q", "85", "-s", f"{monitor.scale:.6f}")
    return await _run("grim", *look, "-o", monitor.name, "-", env=await _session())


async def keep(monitor: Monitor | None) -> Path:
    """Saves a full PNG of one monitor or of all, under the name niri gives its own."""
    folder = Path.home() / "Pictures/Screenshots"
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / f"Screenshot from {datetime.now():%Y-%m-%d %H-%M-%S}.png"
    output = ("-o", monitor.name) if monitor else ()
    await _run("grim", *output, str(path), env=await _session())
    return path


async def hand(work):
    """Runs `work(pointer)`, which takes its time, beside the loop."""
    env = await _session()
    path = Path(env.get("XDG_RUNTIME_DIR", "/")) / env.get("WAYLAND_DISPLAY", "wayland-0")

    def run():
        with Pointer(path) as pointer:
            work(pointer)

    await asyncio.to_thread(run)


async def write(text: str):
    # The pause lets the program take in the keyboard that has just appeared.
    seconds = SECONDS + len(text) / 50
    await _run("wtype", "-s", "100", "-d", "4", "--", text, env=await _session(), seconds=seconds)


def chord(keys: str) -> list[str]:
    """"ctrl+shift+t" as arguments of wtype."""
    *held, key = [part.strip() for part in keys.split("+")]
    try:
        held = [MODIFIERS[name.lower()] for name in held]
        # wtype types a character by itself, but knows only names after -k.
        key = [key] if len(key) == 1 and key != "-" else ["-k", KEYS[key.lower()]]
    except KeyError as unknown:
        raise ValueError(f"no key {unknown}") from None
    down = [part for name in held for part in ("-M", name)]
    up = [part for name in reversed(held) for part in ("-m", name)]
    return [*down, *key, *up]


async def press(keys: str):
    await _run("wtype", "-s", "100", *chord(keys), env=await _session())
