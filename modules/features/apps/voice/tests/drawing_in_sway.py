"""Draws over the user's window on two monitors of a hidden sway, one scaled and one rotated.

Started by sway itself, from the check `voice-drawing`. `wev` is the user's window:
it logs everything their mouse and keyboard do.
"""

import asyncio
import json
import os
import re
import subprocess
import time
from pathlib import Path
from unittest import mock

import numpy as np

from voice import draw, screen
from voice.pointer import Pointer
from voice.screen import Monitor

RUNTIME = Path(os.environ["XDG_RUNTIME_DIR"])
RED = np.array([0xFF, 0x4D, 0x4F])
SECONDS = 4


def sway(*words):
    return json.loads(subprocess.run(["swaymsg", "-r", *words], capture_output=True, text=True, check=True).stdout)


def leaves(node):
    if node.get("pid"):
        yield node
    for child in node["nodes"]:
        yield from leaves(child)


def picture(monitor):
    raw = subprocess.run(["grim", "-t", "ppm", "-o", monitor.name, "-"], capture_output=True, check=True).stdout
    width, height = map(int, re.match(rb"P6\s(\d+) (\d+)", raw).groups())
    return np.frombuffer(raw[-width * height * 3 :], np.uint8).reshape(height, width, 3)


async def on(monitor, noticed):
    """One drawing on one monitor, with the user's window below it."""
    sway("[title=.*] move container to output " + monitor.name)
    await asyncio.sleep(1)
    before = picture(monitor)
    noticed.read()

    corners = [[100, 150], [300, 250]]
    started = time.monotonic()
    await draw.show(monitor, [{"kind": "box", "points": corners}], SECONDS)
    await asyncio.sleep(0.5)
    seen = picture(monitor)
    rows, columns = np.nonzero(np.abs(seen.astype(int) - RED).max(axis=2) < 12)
    assert rows.size, "nothing red on the screen"
    # Half of the red line, two of its four pixels, lies outside the corners.
    scale = seen.shape[1] / monitor.width
    got = np.array([columns.min(), rows.min(), columns.max() + 1, rows.max() + 1])
    want = np.array([100, 150, 300, 250]) * scale + np.array([-2, -2, 2, 2]) * scale * 0.75
    assert np.abs(got - want).max() <= scale + 1, (monitor.name, got, want)

    assert "keyboard" not in noticed.read(), "the drawing took the focus"
    # In the middle of the box, and on its line.
    for x, y in ((200, 200), (100, 200)):
        with Pointer(RUNTIME / os.environ["WAYLAND_DISPLAY"]) as pointer:
            left, top, width, height = monitor.place
            pointer.move(left + x / monitor.width * width, top + y / monitor.height * height)
            pointer.click("left", 1)
        await asyncio.sleep(0.3)
        assert re.search(r"button: 272 .*state: 1", noticed.read()), f"the click at {x},{y} did not get through"
    (user,) = leaves(sway("-t", "get_tree"))
    assert user["focused"]
    assert not np.array_equal(picture(monitor), before), "it was gone before its time"

    await asyncio.sleep(max(0, started + SECONDS + 1 - time.monotonic()))
    assert np.array_equal(picture(monitor), before), "the drawing did not go away"
    assert await draw.erase() == 0

    # And sooner, when asked.
    await draw.show(monitor, [{"kind": "label", "points": [[50, 50]], "text": "zażółć"}], 60)
    await asyncio.sleep(0.3)
    assert not np.array_equal(picture(monitor), before)
    assert await draw.erase(monitor) == 1
    await asyncio.sleep(0.3)
    assert np.array_equal(picture(monitor), before), "erase left something"
    assert "keyboard" not in noticed.read()
    print(monitor.name, "is right")


async def main():
    subprocess.Popen(["stdbuf", "-oL", "wev"], stdout=open(RUNTIME / "wev.log", "w"))  # noqa: SIM115
    noticed = open(RUNTIME / "wev.log")  # noqa: SIM115
    for _ in range(100):
        await asyncio.sleep(0.1)
        if any(leaves(sway("-t", "get_tree"))):
            break
    outputs = {o["name"]: o["rect"] for o in sway("-t", "get_outputs")}
    assert len(outputs) == 2, outputs
    wide = max(o["x"] + o["width"] for o in outputs.values())
    high = max(o["y"] + o["height"] for o in outputs.values())
    for name, o in outputs.items():
        place = o["x"] / wide, o["y"] / high, o["width"] / wide, o["height"] / high
        # A picture smaller than the monitor, as Claude gets it.
        await on(Monitor(name, "", True, int(o["width"] * 0.75), int(o["height"] * 0.75), 0.75, place), noticed)
    print("the drawings are right")


async def desktop():
    return dict(os.environ)


try:
    with mock.patch.object(screen, "desktop", desktop):
        asyncio.run(main())
    (RUNTIME / "passed").touch()
finally:
    subprocess.run(["swaymsg", "exit"], check=False)
