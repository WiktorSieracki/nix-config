import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from voice import screen


class Screen(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        env = mock.patch.dict(os.environ, HOME=tmp.name, PATH=f"{tmp.name}:{os.environ['PATH']}")
        env.start()
        self.addCleanup(env.stop)
        self.program("systemctl", "echo WAYLAND_DISPLAY=wayland-7; echo NIRI_SOCKET=/n; echo OTHER=x")
        self.outputs(
            dict(name="DP-6", logical=dict(x=0, y=0, width=1920, height=1080)),
            dict(name="HDMI-A-2", logical=dict(x=1920, y=0, width=1920, height=1080)),
        )
        self.program("grim", 'for last; do :; done; [ "$last" = - ] || exec >"$last"; printf "%s" "$WAYLAND_DISPLAY $*"')

    def program(self, name, script):
        path = self.tmp / name
        path.write_text(f"#!/bin/sh\n{script}\n")
        path.chmod(0o755)

    def outputs(self, *outputs, in_use="DP-6"):
        (self.tmp / "outputs").write_text(json.dumps({o["name"]: o for o in reversed(outputs)}))
        focused = json.dumps({"name": in_use})
        self.program(
            "niri",
            f"""[ "$NIRI_SOCKET" = /n ] || exit 1
            case "$*" in *focused-output) echo '{focused}';; *) cat {self.tmp}/outputs;; esac""",
        )

    async def test_monitors_from_left_to_right(self):
        left, right = await screen.monitors()
        self.assertEqual((left.name, left.side, left.in_use), ("DP-6", "left", True))
        self.assertEqual((right.name, right.side, right.in_use), ("HDMI-A-2", "right", False))
        self.assertLessEqual(left.width * left.height, screen.MOST_PIXELS)
        self.assertAlmostEqual(left.width / left.height, 16 / 9, 2)

    async def test_choice(self):
        for which, name in (("", "DP-6"), ("left", "DP-6"), ("right", "HDMI-A-2"), ("HDMI-A-2", "HDMI-A-2")):
            self.assertEqual((await screen.choose(which)).name, name)
        with self.assertRaisesRegex(ValueError, "HDMI-A-2 .right"):
            await screen.choose("third")

    async def test_positions_on_the_desktop(self):
        left, right = await screen.monitors()
        for monitor, start in ((left, 0), (right, 0.5)):
            x, y = monitor.on_desktop(monitor.width // 2, monitor.height // 2)
            self.assertAlmostEqual(x, start + 0.25, 3)
            self.assertAlmostEqual(y, 0.5, 2)
        for x, y in ((-1, 0), (right.width, 0), (0, right.height)):
            with self.assertRaises(ValueError):
                right.on_desktop(x, y)

    async def test_a_desktop_that_does_not_start_at_zero_and_a_monitor_that_is_off(self):
        self.outputs(
            dict(name="A", logical=dict(x=-1080, y=-200, width=1080, height=1920)),
            dict(name="B", logical=dict(x=0, y=0, width=1280, height=720)),
            dict(name="C", logical=None),
        )
        a, b = await screen.monitors()
        self.assertEqual(a.place, (0, 0, 1080 / 2360, 1))
        self.assertEqual(b.place, (1080 / 2360, 200 / 1920, 1280 / 2360, 720 / 1920))
        # Small enough already.
        self.assertEqual((b.width, b.height, b.scale), (1280, 720, 1))

    async def test_picture_and_kept(self):
        monitor = await screen.choose("right")
        self.assertEqual(
            (await screen.picture(monitor)).decode(),
            f"wayland-7 -t jpeg -q 85 -s {monitor.scale:.6f} -o HDMI-A-2 -",
        )
        self.assertFalse((self.tmp / "Pictures").exists())
        path = await screen.keep(monitor)
        self.assertEqual(path.parent, self.tmp / "Pictures/Screenshots")
        self.assertEqual(path.read_text(), f"wayland-7 -o HDMI-A-2 {path}")
        path = await screen.keep(None)
        self.assertEqual(path.read_text(), f"wayland-7 {path}")

    async def test_failures_are_errors_and_not_a_hang(self):
        monitor = await screen.choose()
        self.program("grim", "echo no display >&2; exit 1")
        with self.assertRaisesRegex(OSError, "no display"):
            await screen.picture(monitor)
        self.program("grim", "exec sleep 9")
        with mock.patch.object(screen, "SECONDS", 0.2), self.assertRaisesRegex(OSError, "did not answer"):
            await screen.picture(monitor)
        self.program("niri", "exit 1")
        with self.assertRaises(OSError):
            await screen.monitors()

    async def test_typing(self):
        self.program("wtype", f'echo "$*" > {self.tmp}/typed')
        await screen.write("-k zażółć")
        self.assertEqual((self.tmp / "typed").read_text(), "-s 100 -d 4 -- -k zażółć\n")
        await screen.press("Ctrl+Shift+T")
        self.assertEqual((self.tmp / "typed").read_text(), "-s 100 -M ctrl -M shift T -m shift -m ctrl\n")

    def test_chords(self):
        self.assertEqual(screen.chord("enter"), ["-k", "Return"])
        self.assertEqual(screen.chord("ctrl+-"), ["-M", "ctrl", "-k", "minus", "-m", "ctrl"])
        for wrong in ("", "super+o", "ctrl+", "bogus"):
            with self.assertRaises(ValueError):
                screen.chord(wrong)
