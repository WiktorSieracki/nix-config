import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import numpy as np

from voice import draw
from voice.audio import FRAME, SOUND_RATE, Microphone, Speaker
from voice.conversation import BYE, CUT_IN, Off, Send, Sentence, State, TurnDone
from voice.ears import Piece
from voice.history import MOST, History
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

    def send(self, text, typed=False):
        self.typed = typed
        self.inbox.put_nowait(text)

    async def remark(self, text):
        self.remarks = [*getattr(self, "remarks", []), text]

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

        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        history = History(self.tmp / "history.jsonl", "boot")
        self.s = Service(FakeEars(), FakeMouth(), new, history, FakeMicrophone(), FakeSpeaker())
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
            self.assertEqual(self.s.mouth.said[-1], BYE)
            self.s.speaker.over.set()
            await asyncio.sleep(0.05)
            self.state(State.WAITING)
            self.assertTrue(session.closed)
        for word in ("tajne", "godzina", "Piąta"):
            self.assertNotIn(word, "".join(logs.output))

    async def test_the_bar_hears_everything(self):
        server = await asyncio.start_unix_server(self.s.answer_command, self.tmp / "s")
        self.addCleanup(server.close)
        reader, writer = await asyncio.open_unix_connection(self.tmp / "s")
        self.addCleanup(writer.close)

        async def news():
            return json.loads(await asyncio.wait_for(reader.readline(), 1))

        writer.write(b"watch\n")
        self.assertEqual(await news(), {"state": "waiting", "drawings": 0, "entries": []})
        await self.hear("Hej Claude, która godzina?")
        self.assertEqual((await news())["state"], "listening")
        await asyncio.sleep(0.9)
        seen = [await news(), await news()]
        entry = next(n["entry"] for n in seen if "entry" in n)
        self.assertEqual((entry["who"], entry["text"]), ("you", "która godzina?"))
        self.assertEqual(seen[-1]["state"], "thinking")
        self.sessions[0].emit(Sentence("Piąta."))
        self.sessions[0].emit(Sentence("I pół."))
        seen = [await news(), await news()]
        self.assertEqual({n["state"] for n in seen}, {"speaking"})
        await self.s.speaker.playing.wait()
        self.s.speaker.over.set()
        entry = (await news())["entry"]
        self.assertEqual((entry["who"], entry["text"], entry["id"]), ("claude", "Piąta. I pół.", 2))

        with mock.patch.object(draw, "count", return_value=1):
            self.s.tell()
        self.assertEqual((await news())["drawings"], 1)
        with mock.patch.object(draw, "erase", mock.AsyncMock()) as erase:
            writer.write(b"erase\n")
            await asyncio.sleep(0.05)
            erase.assert_awaited_once_with()
        writer.write('write "ż\\"ó\\nł"\n'.encode())
        entry = (await news())["entry"]
        self.assertEqual((entry["who"], entry["text"]), ("you", 'ż"ó\nł'))
        writer.close()
        await asyncio.sleep(0.05)
        self.assertEqual(self.s.watchers, set())

    async def test_typed_with_the_microphone_off(self):
        await self.hear("Hej Claude")
        self.s.handle(Off())
        first = self.sessions[-1]
        self.s.typed("  zapamiętaj: 7 ")
        session = self.sessions[-1]
        self.assertIsNot(session, first)
        self.assertEqual((session.inbox.get_nowait(), session.typed), ("zapamiętaj: 7", True))
        self.state(State.THINKING)
        session.emit(Sentence("Dobrze."))
        session.emit(Sentence("Plik: /tmp/a_b"))
        session.emit(TurnDone())
        await asyncio.sleep(0.05)
        self.state(State.OFF)
        self.assertTrue(session.closed)
        self.assertEqual(self.s.mouth.said, [])
        self.assertEqual(
            [(e["who"], e["text"]) for e in self.s.history.entries],
            [("you", "zapamiętaj: 7"), ("claude", "Dobrze.\nPlik: /tmp/a_b")],
        )

    async def test_typed_while_claude_talks_waits_and_mixes_nothing_up(self):
        await self.hear("Hej Claude, opowiedz coś.")
        await asyncio.sleep(0.9)
        session = self.sessions[0]
        session.emit(Sentence("Raz."))
        await asyncio.wait_for(self.s.speaker.playing.wait(), 1)
        self.s.typed("a potem to")
        self.assertEqual(session.inbox.qsize(), 1)
        session.emit(Sentence("Dwa."))
        session.emit(TurnDone())
        for _ in range(2):
            await asyncio.wait_for(self.s.speaker.playing.wait(), 1)
            self.s.speaker.over.set()
            await asyncio.sleep(0.05)
        self.assertEqual(session.inbox.qsize(), 2)
        session.emit(Sentence("Cicho."))
        session.emit(TurnDone())
        self.state(State.LISTENING)
        self.assertEqual(self.s.mouth.said, ["Raz.", "Dwa."])
        self.assertEqual(
            [e["text"] for e in self.s.history.entries], ["opowiedz coś.", "Raz. Dwa.", "a potem to", "Cicho."]
        )

    async def test_the_history_holds_what_was_said_and_not_twice(self):
        await self.hear("Hej Claude, opowiedz coś.")
        await asyncio.sleep(0.9)
        self.sessions[0].emit(Sentence("Raz."))
        self.s.hush()
        self.s.write_down("Raz.")
        self.s.write_down("Dwa.")
        self.s.act(Send(f"{CUT_IN}Dwa.]\ndalej"))
        self.s.write_down("Dwa.")
        kept = History(self.tmp / "history.jsonl", "boot")
        texts = [(e["who"], e["text"]) for e in kept.entries]
        self.assertEqual(texts, [("you", "opowiedz coś."), ("claude", "Raz. Dwa."), ("you", "dalej"), ("claude", "Dwa.")])
        self.assertEqual((self.tmp / "history.jsonl").stat().st_mode & 0o777, 0o600)

    def test_the_history_goes_on_until_the_computer_starts_again(self):
        path, words = self.tmp / "h", lambda history: [e["text"] for e in history.entries]
        History(path, "monday").add("you", "raz")
        # Only the service was started again.
        same = History(path, "monday")
        self.assertEqual(words(same), ["raz"])
        same.add("claude", "dwa")
        self.assertEqual(words(History(path, "monday")), ["raz", "dwa"])
        # The computer was started again. Nothing was said yet, twice.
        for _ in range(2):
            self.assertEqual(words(History(path, "tuesday")), [])
        self.assertEqual(History(path, "tuesday").add("you", "trzy")["id"], 1)
        self.assertEqual(words(History(path, "tuesday")), ["trzy"])
        # What was said before is out of the panel, not gone.
        old = self.tmp / "h-before"
        self.assertEqual([e["text"] for e in map(json.loads, old.read_text().splitlines()) if "text" in e], ["raz", "dwa"])
        self.assertEqual(old.stat().st_mode & 0o777, 0o600)

    def test_a_history_from_before_it_knew_about_starts_is_an_old_one(self):
        line = '{"id": 7, "time": 1, "who": "you", "text": "dawno"}\n'
        (self.tmp / "h").write_text(line)
        self.assertEqual(History(self.tmp / "h", "boot").entries, [])
        self.assertEqual((self.tmp / "h-before").read_text(), line)

    async def test_the_history_stays_small_and_survives_a_broken_file(self):
        history = History(self.tmp / "h", "boot")
        for n in range(MOST + 5):
            history.add("you", str(n))
        self.assertEqual(len(History(self.tmp / "h", "boot").entries), MOST)
        self.assertEqual(History(self.tmp / "h", "boot").add("you", "x")["id"], MOST + 6)
        (self.tmp / "h").write_text("{")
        with self.assertLogs("voice", "WARNING"):
            self.assertEqual(History(self.tmp / "h", "boot").entries, [])

    async def test_a_remark_while_it_works(self):
        await self.hear("Hej Claude, dopisz mleko")
        await asyncio.sleep(0.9)
        session = self.sessions[0]
        await self.hear("Mhm.")
        await self.hear("i jeszcze masło")
        await asyncio.sleep(0.9)
        session.emit(Sentence("Dopisałem."))
        self.assertEqual(session.remarks, ["i jeszcze masło"])
        self.assertFalse(session.stopped)
        self.assertEqual([e["text"] for e in self.s.history.entries], ["dopisz mleko", "i jeszcze masło", "Dopisałem."])

    async def test_goodbye_while_it_talks(self):
        await self.hear("Hej Claude, opowiedz bajkę")
        await asyncio.sleep(0.9)
        session = self.sessions[0]
        session.emit(Sentence("Dawno temu."))
        await asyncio.wait_for(self.s.speaker.playing.wait(), 1)
        await self.hear("Dzięki, cloud.")
        await asyncio.sleep(0.9)
        session.emit(Sentence("Za górami."))
        # Its goodbye is an entry of its own, not the end of the fairy tale.
        self.assertEqual([e["text"] for e in self.s.history.entries], ["opowiedz bajkę", "Dawno temu.", BYE])
        self.assertIsNone(self.s.session)
        await asyncio.wait_for(self.s.speaker.playing.wait(), 1)
        self.s.speaker.over.set()
        await self.hear("a co jutro?")
        self.state(State.WAITING)
        self.assertEqual(len(self.sessions), 1)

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
