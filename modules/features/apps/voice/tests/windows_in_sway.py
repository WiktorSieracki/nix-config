"""Claude works in one window while the user is in another, on a hidden sway.

Started by sway itself, from the check `voice-windows`. `wev` is the user's
window: it logs everything their mouse and keyboard do.
"""

import asyncio
import json
import os
import re
import subprocess
import time
from pathlib import Path
from unittest import mock

from voice import windows
from voice.pointer import Pointer
from voice.windows import Window, Windows

RUNTIME = Path(os.environ["XDG_RUNTIME_DIR"])


def sway(*words):
    return json.loads(subprocess.run(["swaymsg", "-r", *words], capture_output=True, text=True, check=True).stdout)


def leaves(node):
    if node.get("pid"):
        yield Window(node["id"], node["name"], node["app_id"] or "", node["pid"], node["focused"])
    for child in node["nodes"]:
        yield from leaves(child)


async def in_sway():
    return list(leaves(sway("-t", "get_tree")))


def picture():
    """With the cursor in it."""
    return subprocess.run(["grim", "-c", "-t", "ppm", "-"], capture_output=True, check=True).stdout


def opened(count):
    for _ in range(100):
        time.sleep(0.1)
        if len(list(leaves(sway("-t", "get_tree")))) == count:
            return
    raise AssertionError(f"there are not {count} windows")


async def main():
    subprocess.Popen(["form"])
    opened(1)
    subprocess.Popen(["stdbuf", "-oL", "wev"], stdout=open(RUNTIME / "wev.log", "w"))  # noqa: SIM115
    opened(2)

    def user_is_here():
        user = next(w for w in leaves(sway("-t", "get_tree")) if w.app != form.app)
        return user.in_use

    form = await windows.choose("form")
    with Pointer(RUNTIME / os.environ["WAYLAND_DISPLAY"]) as pointer:
        pointer.move(0.75, 0.5)
        time.sleep(1)
        assert user_is_here()
        before = picture()
        noticed = open(RUNTIME / "wev.log")  # noqa: SIM115
        assert "enter" in (seen := noticed.read()), seen[-2000:]

        hands = Windows()
        text = await hands.read(form)
        print(text)
        numbers = {name: int(n) for n, name in re.findall(r"\[(\d+)\] [\w ]+ “(.*?)”", text)}
        assert "hunter2" not in text
        assert "disabled" in next(line for line in text.splitlines() if "Not now" in line)
        assert "pressed" in await hands.act(numbers["Press me"], "press")
        assert "typed zażółć" in await hands.act(numbers["Name"], "type", "zażółć")
        for wrong in ((numbers["Not now"], "press"), (numbers["Press me"], "type", "x"), (999, "press")):
            try:
                raise AssertionError(await hands.act(*wrong))
            except ValueError as refused:
                print("refused:", refused)
        hands.close()

        assert noticed.read() == "", "the user's window noticed something"
        assert user_is_here()
        after = picture()
        # The form is on the left and has changed; the user's half has not.
        width, height = map(int, re.match(rb"P6\s(\d+) (\d+)", before).groups())
        assert before != after, "the form did not change"
        row, head = width * 3, len(before) - width * 3 * height
        assert all(
            before[head + y * row + row // 2 + 30 : head + (y + 1) * row] == after[head + y * row + row // 2 + 30 : head + (y + 1) * row]
            for y in range(height)
        ), "the cursor or the user's window changed"

        # That it would have been noticed.
        pointer.move(0.8, 0.6)
        time.sleep(0.5)
        assert "motion" in noticed.read(), "wev did not see the mouse move"
        assert picture() != after
    print("the user was not disturbed")


try:
    with mock.patch.object(windows, "windows", in_sway):
        asyncio.run(main())
    (RUNTIME / "passed").touch()
finally:
    subprocess.run(["swaymsg", "exit"], check=False)
