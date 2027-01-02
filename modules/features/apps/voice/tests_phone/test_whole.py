"""The phone's program against the service, with the real models on both ends."""

import asyncio
import os
import signal
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

import numpy as np
from piper import SynthesisConfig

from voice.conversation import Sentence, State, TurnDone
from voice.mouth import Mouth
from voice.phone import PhoneService

from .test_server import FakeSession

RATE = 16000
# Sound in real time: silence, or the file that was put there.
PAREC = """
import os, sys, time
said = os.environ["SAID"]
began, sent = time.monotonic(), 0
while True:
    data = bytes(3200)
    if os.path.exists(said):
        data = open(said, "rb").read()
        os.unlink(said)
    sys.stdout.buffer.write(data)
    sys.stdout.buffer.flush()
    sent += len(data) / 32000
    time.sleep(max(0, began + sent - time.monotonic()))
"""
PACAT = """
import os, sys
open(os.environ["PLAYED"], "ab").write(sys.stdin.buffer.read())
"""


class Whole(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.tmp = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.mouth = Mouth(Path(os.environ["VOICE_MODELS"]))
        for name, code in (("parec", PAREC), ("pacat", PACAT), ("pactl", ""), ("am", ""), ("pulseaudio", "import time; time.sleep(999)")):
            (self.tmp / name).write_text(f"#!{sys.executable}\n{code}")
            (self.tmp / name).chmod(0o755)
        self.said, self.played = self.tmp / "said", self.tmp / "played"
        self.sessions, self.came = [], []

        def new(emit, resume):
            self.sessions.append(FakeSession(emit, resume))
            return self.sessions[-1]

        async def find(*_):
            return "127.0.0.1"

        self.s = PhoneService("phone", self.mouth, new, SimpleNamespace(boot=""), self.tmp / "h", find, port=0)
        news = self.s.news
        self.s.news = lambda n: (self.came.append(n) if n.keys() & {"speech", "started"} else None, news(n))
        for work in (self.s.listen(), self.s.talk()):
            self.addCleanup(asyncio.create_task(work).cancel)
        while not self.s.port:
            await asyncio.sleep(0.01)

    async def start(self):
        env = dict(os.environ, PATH=f"{self.tmp}:{os.environ['PATH']}", SAID=str(self.said), PLAYED=str(self.played),
                   VOICE_SERVER="127.0.0.1", VOICE_PORT=str(self.s.port))  # fmt: skip
        code = "import voice_phone as v; v.in_tailnet = lambda _: True; v.listen('p1')"
        self.phone = await asyncio.create_subprocess_exec(sys.executable, "-c", code, env=env, start_new_session=True)
        await self.until(lambda: self.s.speaker.writer, 30)
        await asyncio.sleep(3)  # its models

    def say(self, text):
        # Piper varies every reading a little; a test has to hear the same one.
        steady = SynthesisConfig(noise_scale=0, noise_w_scale=0)
        made = np.concatenate([x.audio_float_array for x in self.mouth.voice.synthesize(text, steady)])
        at = np.arange(0, len(made) - 1, self.mouth.rate / RATE)
        new = self.said.with_suffix(".new")
        new.write_bytes((np.interp(at, np.arange(len(made)), made) * 32767).astype("<i2").tobytes() + bytes(RATE * 2))
        new.replace(self.said)
        return len(at) / RATE + 2.5

    async def until(self, true, seconds):
        for _ in range(int(seconds * 20)):
            if true():
                return True
            await asyncio.sleep(0.05)
        return False

    async def test_from_waking_to_silence(self):
        await self.start()
        for text in ("Dobry wieczór, co dziś na obiad?", "Hej Klaudia, podaj mi ten klocek."):
            await asyncio.sleep(self.say(text))
        self.assertEqual(self.came, [], "the phone sent what was not meant for Claude")

        # Any one spelling can be misheard; see notes.md, 2026-12-30.
        for name in ("Klod,", "Kloud,", "Klaud,", "Klot,", "Klod."):
            seconds = self.say(f"Hej {name} co mam dziś na liście?")
            if await self.until(lambda: self.s.conversation.state is not State.WAITING, seconds):
                break
        self.assertTrue(await self.until(lambda: self.sessions and self.sessions[0].sent, 5), self.came)
        session = self.sessions[0]
        self.assertIn("na liście", session.sent[0])

        session.emit(Sentence("Masz dwa zadania."))
        session.emit(TurnDone())
        self.assertTrue(await self.until(lambda: self.s.conversation.state is State.LISTENING, 10))
        # The signals and the sentence, whole.
        sentence = len(self.mouth.synthesize("Masz dwa zadania.")) * 2
        self.assertGreater(self.played.stat().st_size, sentence * 0.7)

        seconds = self.say("Dzięki, to wszystko.")
        self.assertTrue(await self.until(lambda: self.s.conversation.state is State.WAITING, seconds + 3), self.came)
        self.came.clear()
        await asyncio.sleep(self.say("A teraz rozmawiamy o czymś innym."))
        self.assertEqual(self.came, [])

        # What `run` does when the desktop is on again: nothing of it stays.
        os.killpg(self.phone.pid, signal.SIGTERM)
        await self.phone.wait()
        self.assertTrue(await self.until(lambda: self.s.speaker.writer is None, 3))
        self.assertRaises(ProcessLookupError, os.killpg, self.phone.pid, 0)
