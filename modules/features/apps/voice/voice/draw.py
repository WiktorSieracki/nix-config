"""Shows the user something by drawing on top of their windows.

Each monitor has at most one drawing. It is a small quickshell of its own
(drawing.qml), which ends by itself, also when the conversation is over.
"""

import asyncio
import json
from pathlib import Path

from . import screen
from .screen import Monitor

COLOURS = {"red": "#ff4d4f", "yellow": "#ffd43b", "green": "#51cf66", "blue": "#4dabf7"}
# How many places each kind needs; a line takes any number from two.
KINDS = {"box": 2, "circle": 2, "arrow": 2, "underline": 2, "line": 2, "label": 1}
LONGEST_TEXT = 200
SECONDS = (2, 300)
MOST_SHAPES = 30
MOST_POINTS = 500

_shown: dict[str, asyncio.subprocess.Process] = {}
_readers: set[asyncio.Task] = set()


def _nobody():
    pass


# Called whenever a drawing appears or goes, for the eraser in the bar.
changed = _nobody


def count() -> int:
    return len(_shown)


def _place(monitor: Monitor, x, y) -> tuple[float, float]:
    """A pixel of the picture as a share of the monitor. On the edge counts as inside."""
    if not (0 <= x <= monitor.width and 0 <= y <= monitor.height):
        raise ValueError(f"{x},{y} is outside the {monitor.width} by {monitor.height} picture")
    return x / monitor.width, y / monitor.height


def prepare(monitor: Monitor, shapes: list[dict], seconds: float) -> dict:
    """What drawing.qml reads. Raises ValueError for what cannot be drawn."""
    if not 1 <= len(shapes) <= MOST_SHAPES:
        raise ValueError(f"give 1 to {MOST_SHAPES} shapes")
    ready = []
    for shape in shapes:
        kind, text = shape["kind"], " ".join(str(shape.get("text", "")).split())
        if kind not in KINDS:
            raise ValueError(f"no shape {kind}")
        if len(text) > LONGEST_TEXT:
            raise ValueError(f"a text has at most {LONGEST_TEXT} characters")
        if kind == "label" and not text:
            raise ValueError("a label needs a text")
        points = [_place(monitor, x, y) for x, y in shape["points"]]
        if len(points) < KINDS[kind] or len(points) > (MOST_POINTS if kind == "line" else KINDS[kind]):
            raise ValueError(f"wrong number of points for a {kind}")
        ready.append(
            {
                "kind": "line" if kind == "underline" else kind,
                "points": points,
                "colour": COLOURS[shape.get("colour", "red")],
                "text": text,
            }
        )
    shortest, longest = SECONDS
    return {"monitor": monitor.name, "shapes": ready, "seconds": min(longest, max(shortest, float(seconds)))}


async def show(monitor: Monitor, shapes: list[dict], seconds: float) -> float:
    """Draws, in place of what was drawn on that monitor. Returns for how many seconds."""
    drawing = prepare(monitor, shapes, seconds)
    env = {**await screen.desktop(), "VOICE_DRAWING": json.dumps(drawing), "QT_QPA_PLATFORM": "wayland"}
    process = await asyncio.create_subprocess_exec(
        "quickshell", "--no-color", "-p", str(Path(__file__).with_name("drawing.qml")),
        env=env,
        stdin=asyncio.subprocess.DEVNULL,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.STDOUT,
    )  # fmt: skip
    try:
        await asyncio.wait_for(_until_shown(process), screen.SECONDS)
    except BaseException as error:
        await _end(process)
        if isinstance(error, TimeoutError):
            raise OSError("the drawing did not appear") from None
        raise
    # Only now, so that the old one does not leave a gap.
    before, _shown[monitor.name] = _shown.get(monitor.name), process
    reader = asyncio.create_task(_watch(monitor.name, process))
    _readers.add(reader)
    reader.add_done_callback(_readers.discard)
    changed()
    if before:
        await _end(before)
    return drawing["seconds"]


async def _watch(name: str, process):
    """Until it is gone, however that comes."""
    # Somebody has to read what it writes, or it would block.
    await process.stdout.read()
    await process.wait()
    if _shown.get(name) is process:
        del _shown[name]
        changed()


async def _until_shown(process):
    lines = []
    async for line in process.stdout:
        if b"voice-drawing: shown" in line:
            return
        lines.append(line.decode(errors="replace").strip())
    raise OSError("the drawing did not appear: " + " ".join(lines)[-300:])


async def _end(process):
    if process.returncode is None:
        process.terminate()
    try:
        await asyncio.wait_for(process.wait(), 2)
    except TimeoutError:
        process.kill()
        await process.wait()


async def erase(monitor: Monitor | None = None) -> int:
    """Takes away the drawing of one monitor or all of them. Returns how many there were."""
    names = [monitor.name] if monitor else list(_shown)
    gone = [_shown.pop(name) for name in names if name in _shown]
    if gone:
        changed()
    there = [process for process in gone if process.returncode is None]
    await asyncio.gather(*(_end(process) for process in there))
    return len(there)
