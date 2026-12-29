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
        self.program("niri", """[ "$NIRI_SOCKET" = /n ] && echo '{"name": "DP-6"}'""")
        self.program("grim", 'for last; do :; done; [ "$last" = - ] || exec >"$last"; printf "%s" "$WAYLAND_DISPLAY $*"')

    def program(self, name, script):
        path = self.tmp / name
        path.write_text(f"#!/bin/sh\n{script}\n")
        path.chmod(0o755)

    async def test_the_monitor_in_use(self):
        self.assertEqual(await screen.capture(), (b"wayland-7 -t jpeg -q 85 -o DP-6 -", None))
        self.assertFalse((self.tmp / "Pictures").exists())

    async def test_all_monitors(self):
        self.assertEqual((await screen.capture(everything=True))[0], b"wayland-7 -t jpeg -q 85 -")
        self.program("niri", "exit 1")
        self.assertEqual((await screen.capture())[0], b"wayland-7 -t jpeg -q 85 -")

    async def test_kept(self):
        _, path = await screen.capture(keep=True)
        self.assertEqual(path.parent, self.tmp / "Pictures/Screenshots")
        self.assertEqual(path.read_text(), f"wayland-7 -o DP-6 {path}")

    async def test_failures_are_errors_and_not_a_hang(self):
        self.program("grim", "echo no display >&2; exit 1")
        with self.assertRaisesRegex(OSError, "no display"):
            await screen.capture()
        self.program("grim", "exec sleep 9")
        with mock.patch.object(screen, "SECONDS", 0.2), self.assertRaisesRegex(OSError, "did not answer"):
            await screen.capture(everything=True)
