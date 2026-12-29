import asyncio
import sys
import unittest

import numpy as np

from voice.audio import FRAME, SOUND_RATE, Microphone, Speaker
from voice.conversation import Sentence, State, TurnDone
from voice.ears import Piece
from voice.service import Service

SILENCE = np.zeros(4, dtype=np.int16)


class FakeEars:
    """A "frame" is already a text."""

    def feed(self, frame):
        return False, [Piece(frame, 0.0)]

    def transcribe(self, samples):
        return samples

    def reset(self):
        pass


class FakeMicrophone:
    def __init__(self):
        self.queue = asyncio.Queue()
        self.on = True

    async def frames(self):
        while True:
            yield await self.queue.get()

    def switch(self, on):
        self.on = on


class FakeSpeaker:
    def __init__(self):
        self.playing = asyncio.Event()
        self.over = asyncio.Event()

    async def play(self, samples, rate):
        if rate == SOUND_RATE:
            return
        self.playing.set()
        await self.over.wait()
        self.over.clear()
        self.playing.clear()

    def hush(self):
        if self.playing.is_set():
            self.over.set()


class FakeMouth:
    rate = 1

    def __init__(self):
        self.said = []

    def synthesize(self, text):
        self.said.append(text)
        return SILENCE


class FakeSession:
    def __init__(self, emit, resume):
        self.emit = emit
        self.inbox = asyncio.Queue()
        self.closed = self.stopped = False

    def send(self, text):
        self.inbox.put_nowait(text)

    async def interrupt(self):
        self.stopped = True

    async def close(self):
        self.closed = True

    def answer(self, key, allowed):
        pass


class Whole(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.sessions = []

        def new(emit, resume):
            self.sessions.append(FakeSession(emit, resume))
            return self.sessions[-1]

        self.s = Service(FakeEars(), FakeMouth(), new, FakeMicrophone(), FakeSpeaker())
        for work in (self.s.listen(), self.s.talk()):
            self.addCleanup(asyncio.create_task(work).cancel)

    async def hear(self, text):
        self.s.microphone.queue.put_nowait(text)
        await asyncio.sleep(0.05)

    def state(self, want):
        self.assertIs(self.s.conversation.state, want)

    async def test_from_waking_to_waiting(self):
        with self.assertLogs("voice", "INFO") as logs:
            await self.hear("tajne sprawy przed hasłem")
            await self.hear("Hej Claude, która godzina?")
            await asyncio.sleep(0.9)
            session = self.sessions[0]
            self.assertEqual(session.inbox.get_nowait(), "która godzina?")
            session.emit(Sentence("Piąta."))
            session.emit(Sentence("Piąta."))  # the same words twice are two sentences
            session.emit(TurnDone())
            for _ in range(2):
                await asyncio.wait_for(self.s.speaker.playing.wait(), 1)
                self.state(State.SPEAKING)
                self.s.speaker.over.set()
                await asyncio.sleep(0.05)
            self.state(State.LISTENING)
            await self.hear("Dzięki, to wszystko")
            self.state(State.WAITING)
            self.assertTrue(session.closed)
        for word in ("tajne", "godzina", "Piąta"):
            self.assertNotIn(word, "".join(logs.output))

    async def test_stop_cuts_and_old_news_is_dropped(self):
        await self.hear("Hej Claude, opowiedz bajkę")
        await asyncio.sleep(0.9)
        old = self.sessions[0]
        old.emit(Sentence("Dawno temu."))
        await asyncio.wait_for(self.s.speaker.playing.wait(), 1)
        await self.hear("stop")
        self.state(State.LISTENING)
        self.assertTrue(old.stopped)
        self.assertFalse(self.s.speaker.playing.is_set())
        await self.hear("to wszystko")
        await self.hear("Hej Claude")
        old.emit(Sentence("I żyli długo."))
        self.state(State.LISTENING)
        self.assertNotIn("I żyli długo.", self.s.mouth.said)


class Devices(unittest.IsolatedAsyncioTestCase):
    async def test_microphone_comes_back(self):
        code = f"import sys; sys.stdout.buffer.write(bytes({FRAME * 2}))"
        mic = Microphone(f"{sys.executable} -c '{code}'", retry=0.01)
        with self.assertLogs("voice", "WARNING"):
            frames = mic.frames()
            for _ in range(3):
                self.assertEqual(len(await asyncio.wait_for(anext(frames), 5)), FRAME)
            await frames.aclose()

    async def test_switching_off_lets_go_of_the_microphone(self):
        mic = Microphone("cat /dev/zero", retry=0.01)
        frames = mic.frames()
        await anext(frames)
        mic.switch(False)
        waiting = asyncio.create_task(anext(frames))
        await asyncio.sleep(0.1)
        self.assertFalse(waiting.done())
        self.assertIsNotNone(mic.process.returncode)
        mic.switch(True)
        await asyncio.wait_for(waiting, 5)
        await frames.aclose()

    async def test_hush_ends_the_sound_at_once(self):
        speaker = Speaker("sleep 5")
        playing = asyncio.create_task(speaker.play(SILENCE, 1))
        await asyncio.sleep(0.1)
        speaker.hush()
        await asyncio.wait_for(playing, 0.1)
