"""The widget in noctalia's bar on two monitors of a hidden sway.

Started by sway itself, from the check `voice-bar`. The service is the real one with
made-up ears, mouth and Claude; noctalia and the drawings are real. The pictures end
up in the result of the check.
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

from tests.test_service import FakeEars, FakeMicrophone, FakeMouth, FakeSession, FakeSpeaker
from voice import draw, screen
from voice.conversation import Off, On, Sentence, TurnDone
from voice.history import History
from voice.pointer import Pointer
from voice.screen import Monitor
from voice.service import Service

RUNTIME = Path(os.environ["XDG_RUNTIME_DIR"])
PICTURES = RUNTIME / "pictures"
NAMES = ("HEADLESS-1", "HEADLESS-2")
WIDTH, HEIGHT = 1280, 720
BAR = 45
BAR_MIDDLE = 15
# An icon in the bar, and what is between two of them.
ICON, GAP = 25, 6
MONITORS = [Monitor(name, "", True, WIDTH, HEIGHT, 1, (n / 2, 0, 0.5, 1)) for n, name in enumerate(NAMES)]
LONG = "To jest długa odpowiedź, która nie mieści się w trzech wierszach panelu. " * 8


def picture(monitor, name=""):
    path = PICTURES / f"{name}-{monitor.name}.png"
    if name:
        subprocess.run(["grim", "-o", monitor.name, str(path)], check=True)
    raw = subprocess.run(["grim", "-t", "ppm", "-o", monitor.name, "-"], capture_output=True, check=True).stdout
    return np.frombuffer(raw[-WIDTH * HEIGHT * 3 :], np.uint8).reshape(HEIGHT, WIDTH, 3).astype(int)


def difference(before, after, bar):
    """Where two pictures differ: left, top, right, bottom. Of the bar only the last quarter: the clock
    and the workspaces, which show where the mouse is, change by themselves."""
    changed = np.abs(before - after).max(axis=2) > 24
    if bar:
        changed[BAR:] = changed[:, : WIDTH * 3 // 4] = False
    else:
        changed[:BAR] = False
    rows, columns = np.nonzero(changed)
    return (columns.min(), rows.min(), columns.max(), rows.max()) if rows.size else None


class Mouse:
    """There all the time, like a real one: a program that gets its first mouse with the click misses it."""

    def __init__(self):
        self.pointer = Pointer(RUNTIME / os.environ["WAYLAND_DISPLAY"])
        self.pointer.move(0.15, 0.95)

    def click(self, monitor, x, y):
        left, top, width, height = monitor.place
        self.pointer.move(left + x / WIDTH * width, top + y / HEIGHT * height)
        time.sleep(0.2)
        self.pointer.click("left", 1)
        # Away again, or a tooltip stays on the picture.
        self.pointer.move(left + 0.3 * width, top + 0.95 * height)


def status():
    done = subprocess.run(["noctalia-shell", "ipc", "call", "plugin:voice", "getStatus"], capture_output=True, text=True)
    return json.loads(done.stdout) if done.returncode == 0 and done.stdout.startswith("{") else {}


async def until(seconds=10, **want):
    seen = {}
    for _ in range(seconds * 5):
        seen = await asyncio.to_thread(status)
        if all(seen.get(key) == value for key, value in want.items()):
            await asyncio.sleep(0.8)  # For the animations.
            return seen
        await asyncio.sleep(0.2)
    raise AssertionError(f"wanted {want}, the bar has {seen}")


async def main():
    PICTURES.mkdir()
    sessions = []

    def new(emit, resume):
        sessions.append(FakeSession(emit, resume))
        return sessions[-1]

    history = History(RUNTIME / "history.jsonl", "boot")
    for n in range(12):
        history.add("claude" if n % 2 else "you", f"Starszy wpis {n}")
    service = Service(FakeEars(), FakeMouth(), new, history, FakeMicrophone(), FakeSpeaker())
    # First the bar, then the service, as at login.
    subprocess.Popen(["noctalia-shell"], stdout=open(RUNTIME / "noctalia.log", "w"), stderr=subprocess.STDOUT)  # noqa: SIM115
    await until(40, look="gone")
    mouse = Mouse()
    running = asyncio.create_task(service.run(RUNTIME / "voice.sock"))
    await until(look="waiting", entries=12, drawings=0)
    await asyncio.sleep(3)
    idle = [picture(m, "1-idle") for m in MONITORS]
    for monitor, before in zip(MONITORS, idle, strict=True):
        assert before[HEIGHT // 2, WIDTH // 2].max() == 0, f"something covers {monitor.name}"

    # --- the state

    async def shows(look, name):
        await until(look=look)
        for monitor, before in zip(MONITORS, idle, strict=True):
            assert difference(before, picture(monitor, name), bar=True), f"{monitor.name} does not show {look}"

    service.microphone.queue.put_nowait("Hej Claude.")
    await shows("listening", "2-listening")
    service.microphone.queue.put_nowait("Opowiedz mi coś długiego.")
    await shows("thinking", "3-thinking")
    sessions[0].emit(Sentence(LONG.strip()))
    await shows("speaking", "4-speaking")
    sessions[0].emit(TurnDone())
    service.speaker.over.set()
    await until(look="listening", entries=14)
    service.microphone.queue.put_nowait("Dzięki, to wszystko.")
    await until(look="waiting")
    for monitor, before in zip(MONITORS, idle, strict=True):
        assert not difference(before, picture(monitor), bar=True), f"{monitor.name} is not back at rest"

    for monitor, before in zip(MONITORS, idle, strict=True):
        # --- the eraser
        for way in ("click", "alone"):
            await draw.show(monitor, [{"kind": "box", "points": [[300, 300], [500, 400]]}], 60 if way == "click" else 4)
            await until(drawings=1)
            eraser = difference(before, picture(monitor, "5-eraser"), bar=True)
            assert eraser and eraser[2] - eraser[0] <= ICON, f"no eraser, or more than an icon: {eraser}"
            other = MONITORS[1 - MONITORS.index(monitor)]
            assert difference(idle[MONITORS.index(other)], picture(other), bar=True), "the other bar has no eraser"
            if way == "click":
                mouse.click(monitor, eraser[0] + ICON / 2, BAR_MIDDLE)
                await until(2, drawings=0)
            else:
                await until(8, drawings=0)
            after = picture(monitor, f"6-erased-{way}")
            assert not difference(before, after, bar=True), "the eraser stayed"
            assert not difference(before, after, bar=False), "the drawing stayed"

        # --- the panel: the state's icon is right of where the eraser was
        state = eraser[0] + ICON * 1.5 + GAP, BAR_MIDDLE
        mouse.click(monitor, *state)
        await asyncio.sleep(1.5)
        folded = picture(monitor, "7-panel-folded")
        panel = difference(before, folded, bar=False)
        assert panel, "no panel"
        # The newest entry, which is long, is at the bottom, above the field.
        newest = (panel[0] + panel[2]) / 2, panel[3] - 90
        mouse.click(monitor, *newest)
        await until(open=[14])
        unfolded = picture(monitor, "8-panel-unfolded")
        assert difference(folded, unfolded, bar=False), "nothing unfolded"
        mouse.click(monitor, *newest)
        await until(open=[])
        again = picture(monitor)
        # Without the field, where the cursor blinks.
        folded[panel[3] - 60 :] = again[panel[3] - 60 :] = 0
        assert not difference(folded, again, bar=False), "it did not fold back"
        mouse.click(monitor, *state)
        await asyncio.sleep(1.5)
        assert not difference(before, picture(monitor), bar=False), "the panel did not close"
        print(monitor.name, "is right")

    # --- typing, with the microphone off; nothing is clicked but the icon
    monitor, before = MONITORS[0], idle[0]
    spoken = list(service.mouth.said)
    service.handle(Off())
    service.microphone.switch(False)
    await until(look="off")
    mouse.click(monitor, *state)
    await asyncio.sleep(1.5)
    await screen.write("Zapamiętaj słowo: żółw")
    await asyncio.sleep(0.5)
    picture(monitor, "9-typed")
    assert not sessions[1:], "sent before Enter"
    await screen.press("enter")
    await until(look="thinking", entries=15)
    assert sessions[1].inbox.get_nowait() == "Zapamiętaj słowo: żółw" and sessions[1].typed
    sessions[1].emit(Sentence("Zapamiętałem: żółw."))
    sessions[1].emit(TurnDone())
    await until(look="off", entries=16)
    picture(monitor, "10-answered")
    assert service.mouth.said == spoken and not service.speaker.playing.is_set(), "it was read aloud"
    # A draft outlives the panel.
    await screen.write("szkic")
    for _ in range(2):
        mouse.click(monitor, *state)
        await asyncio.sleep(1.5)
    await screen.press("enter")
    await until(entries=17)
    assert sessions[2].inbox.get_nowait() == "szkic"
    sessions[2].emit(TurnDone())
    mouse.click(monitor, *state)
    await asyncio.sleep(1.5)
    assert not difference(before, picture(monitor), bar=False), "the panel did not close"
    service.handle(On())
    service.microphone.switch(True)

    # --- the service goes and comes back
    running.cancel()
    for writer in list(service.watchers):
        writer.close()
    await until(look="gone")
    again = asyncio.create_task(service.run(RUNTIME / "voice.sock"))
    await until(look="waiting", entries=17)
    again.cancel()
    print("the bar is right")


async def desktop():
    return dict(os.environ)


try:
    with mock.patch.object(screen, "desktop", desktop):
        asyncio.run(main())
    (RUNTIME / "passed").touch()
except BaseException:
    log = (RUNTIME / "noctalia.log").read_text(errors="replace") if (RUNTIME / "noctalia.log").exists() else ""
    print(*[line for line in re.sub(r"\x1b\[[\d;]*m", "", log).splitlines() if re.search("voice|rror|WARN", line)][-25:], sep="\n")
    for monitor in MONITORS:
        picture(monitor, "failed")
    raise
finally:
    subprocess.run(["swaymsg", "exit"], check=False)
