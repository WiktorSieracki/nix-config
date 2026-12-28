"""The mouse and keyboard on two monitors of a hidden sway, one scaled and one rotated.

Started by sway itself, from the check `voice-hands`. `wev` logs what a program gets.
"""

import json
import os
import re
import subprocess
import time
from pathlib import Path

from voice.pointer import Pointer
from voice.screen import chord

RUNTIME = Path(os.environ["XDG_RUNTIME_DIR"])
PLACES = ((0.1, 0.2), (0.75, 0.85))


def sway(*words):
    return json.loads(subprocess.run(["swaymsg", "-r", *words], capture_output=True, text=True, check=True).stdout)


def window(node, pid):
    if node.get("pid") == pid:
        return node["rect"], node["window_rect"]
    return next((found for child in node["nodes"] if (found := window(child, pid))), None)


def main():
    log = open(RUNTIME / "wev.log", "w+")  # noqa: SIM115
    client = subprocess.Popen(["stdbuf", "-oL", "wev"], stdout=log)
    for _ in range(50):
        time.sleep(0.1)
        if window(sway("-t", "get_tree"), client.pid):
            break

    def heard(work):
        log.seek(0)
        log.truncate()
        work()
        time.sleep(0.5)
        log.seek(0)
        return log.read()

    outputs = {o["name"]: o["rect"] for o in sway("-t", "get_outputs")}
    assert len(outputs) == 2, outputs
    wide = max(o["x"] + o["width"] for o in outputs.values())
    high = max(o["y"] + o["height"] for o in outputs.values())
    for name, o in outputs.items():
        sway("[title=.*] move container to output " + name)
        time.sleep(0.5)
        rect, inner = window(sway("-t", "get_tree"), client.pid)
        for across, down in PLACES:
            x, y = o["x"] + across * o["width"], o["y"] + down * o["height"]

            def work(x=x, y=y):
                with Pointer(RUNTIME / os.environ["WAYLAND_DISPLAY"]) as pointer:
                    pointer.move(x / wide, y / high)
                    pointer.click("right", 2)
                    pointer.scroll("down", 3)

            text = heard(work)
            got = [float(v) for v in re.findall(r"x, y: ([\d.]+), ([\d.]+)", text)[-1]]
            want = [x - rect["x"] - inner["x"], y - rect["y"] - inner["y"]]
            assert all(abs(a - b) < 1 for a, b in zip(got, want, strict=True)), (name, got, want)
            assert len(re.findall(r"button: 273 .*state: 1", text)) == 2, text
            assert text.count("value120: 120") == 3, text

    def keys(*arguments):
        subprocess.run(["wtype", "-s", "100", *arguments], check=True)

    assert "".join(re.findall(r"utf8: '(.+?)'", heard(lambda: keys("--", "zażółć A/")))) == "zażółć A/"
    for name, symbol in (("ctrl+t", "t"), ("shift+pagedown", "Next"), ("ctrl+/", "slash"), ("-", "minus")):
        text = heard(lambda name=name: keys(*chord(name)))
        assert re.search(rf"sym: {symbol} ", text), (name, text)
    print("the hands work")


try:
    main()
    (RUNTIME / "passed").touch()
finally:
    subprocess.run(["swaymsg", "exit"], check=False)
