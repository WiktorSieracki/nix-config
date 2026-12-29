import asyncio
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from voice import draw, screen
from voice.screen import Monitor

LEFT = Monitor("DP-6", "left", True, 1000, 500, 0.5)
RIGHT = Monitor("HDMI-A-2", "right", False, 1000, 500, 0.5)
BOX = {"kind": "box", "points": [[100, 100], [500, 250]], "text": " Tu \n kliknij "}


class Prepare(unittest.TestCase):
    def test_positions_become_shares(self):
        drawing = draw.prepare(LEFT, [BOX, {"kind": "underline", "points": [[0, 500], [1000, 500]], "colour": "blue"}], 5)
        self.assertEqual((drawing["monitor"], drawing["seconds"]), ("DP-6", 5))
        box, under = drawing["shapes"]
        self.assertEqual((box["kind"], box["text"], box["colour"]), ("box", "Tu kliknij", draw.COLOURS["red"]))
        self.assertEqual(box["points"], [(0.1, 0.2), (0.5, 0.5)])
        self.assertEqual((under["kind"], under["points"], under["colour"]), ("line", [(0, 1), (1, 1)], draw.COLOURS["blue"]))

    def test_it_always_goes_away(self):
        for asked, got in ((0, 2), (-5, 2), (30, 30), (1e9, 300)):
            self.assertEqual(draw.prepare(LEFT, [BOX], asked)["seconds"], got)

    def test_what_cannot_be_drawn(self):
        for wrong in (
            {**BOX, "points": [[100, 100], [1001, 250]]},
            {**BOX, "points": [[-1, 100], [500, 250]]},
            {**BOX, "points": [[100, 100]]},
            {**BOX, "points": [[1, 1], [2, 2], [3, 3]]},
            {**BOX, "points": [[1, 1, 1], [2, 2]]},
            {**BOX, "kind": "star"},
            {**BOX, "colour": "pink"},
            {**BOX, "text": "a" * 201},
            {"kind": "label", "points": [[1, 1]]},
            {"kind": "box"},
        ):
            with self.subTest(wrong), self.assertRaises((ValueError, KeyError)):
                draw.prepare(LEFT, [wrong], 5)
        with self.assertRaises(ValueError):
            draw.prepare(LEFT, [], 5)


class Show(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.program("echo starting; echo '  INFO qml: voice-drawing: shown'; exec sleep 30")
        desk = {**os.environ, "PATH": f"{tmp.name}:{os.environ['PATH']}"}
        for patch in (
            mock.patch.dict(os.environ, desk),
            mock.patch.object(screen, "desktop", mock.AsyncMock(return_value=desk)),
            mock.patch.dict(draw._shown, clear=True),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def program(self, script):
        path = self.tmp / "quickshell"
        path.write_text(f'#!/bin/sh\necho "$VOICE_DRAWING" > {self.tmp}/drawing\n{script}\n')
        path.chmod(0o755)

    async def test_one_drawing_per_monitor(self):
        self.assertEqual(await draw.show(LEFT, [BOX], 9), 9)
        self.assertEqual(json.loads((self.tmp / "drawing").read_text())["monitor"], "DP-6")
        first = draw._shown["DP-6"]
        await draw.show(RIGHT, [BOX], 9)
        await draw.show(LEFT, [BOX], 9)
        self.assertIsNotNone(first.returncode)
        self.assertEqual(draw.count(), 2)
        with mock.patch.object(draw, "changed") as changed:
            self.assertEqual(await draw.erase(LEFT), 1)
            self.assertEqual(await draw.erase(LEFT), 0)
            changed.assert_called_once_with()
        self.assertEqual(await draw.erase(), 1)
        self.assertEqual(draw._shown, {})

    async def test_one_that_went_away_by_itself_is_not_counted(self):
        self.program("echo voice-drawing: shown")
        with mock.patch.object(draw, "changed") as changed:
            await draw.show(LEFT, [BOX], 9)
            for _ in range(100):
                if not draw.count():
                    break
                await asyncio.sleep(0.02)
            self.assertEqual(changed.call_count, 2)
            self.assertEqual(await draw.erase(), 0)

    async def test_failures_leave_the_old_one_and_no_process(self):
        await draw.show(LEFT, [BOX], 9)
        old = draw._shown["DP-6"]
        self.program("echo no such display; exit 1")
        with self.assertRaisesRegex(OSError, "no such display"):
            await draw.show(LEFT, [BOX], 9)
        self.program("exec sleep 30")
        with mock.patch.object(screen, "SECONDS", 0.2), self.assertRaisesRegex(OSError, "did not appear"):
            await draw.show(LEFT, [BOX], 9)
        self.assertIs(draw._shown["DP-6"], old)
        self.assertEqual(await draw.erase(), 1)
