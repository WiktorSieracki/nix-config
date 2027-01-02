"""The server's end, with a phone made of a socket."""

import asyncio
import contextlib
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

import numpy as np

from voice.brain import Session, options
from voice.conversation import Off, Sentence, State, TurnDone
from voice.phone import PhoneService


class Mouth:
    rate = 16000

    def synthesize(self, text):
        return np.arange(1600, dtype=np.int16)


class FakeSession:
    def __init__(self, emit, resume):
        self.emit, self.sent, self.closed = emit, [], False

    def send(self, text, typed=False):
        self.sent.append(text)

    async def interrupt(self):
        pass

    async def close(self):
        self.closed = True


class Line(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.sessions = []
        self.phone = "127.0.0.1"

        def new(emit, resume):
            self.sessions.append(FakeSession(emit, resume))
            return self.sessions[-1]

        async def find(*name):
            return self.phone if name else "127.0.0.1"

        self.memory = SimpleNamespace(boot="boot")
        self.s = PhoneService("phone", Mouth(), new, self.memory, self.tmp / "history.jsonl", find, port=0)
        for work in (self.s.listen(), self.s.talk()):
            self.addCleanup(asyncio.create_task(work).cancel)
        while not self.s.port:
            await asyncio.sleep(0.01)

    async def connect(self, period="p1"):
        reader, writer = await asyncio.open_connection("127.0.0.1", self.s.port)
        self.addCleanup(writer.close)
        self.reader, self.writer = reader, writer
        await self.say(hello=period)

    async def say(self, **news):
        self.writer.write(json.dumps(news).encode() + b"\n")
        await self.writer.drain()

    async def until(self, key, value=None):
        """The next message with this, and the sound in it."""
        async with asyncio.timeout(3):
            while line := await self.reader.readline():
                news = json.loads(line)
                sound = await self.reader.readexactly(news.get("bytes", 0))
                if "play" in news and key != "play":
                    await self.say(played=news["play"])
                if key in news and value in (None, news[key]):
                    return news, sound
        self.fail("the line is closed")

    async def closed(self, reader):
        with contextlib.suppress(ConnectionResetError):
            async with asyncio.timeout(3):
                self.assertEqual(await reader.read(), b"")

    async def test_a_conversation(self):
        await self.connect()
        await self.until("state", "waiting")
        await self.say(speech="Hej Claude, która godzina?", age=1.0)
        await self.until("state", "listening")
        await self.until("state", "thinking")
        session = self.sessions[0]
        self.assertEqual(session.sent, ["która godzina?"])
        session.emit(Sentence("Piąta."))
        await self.until("state", "speaking")
        news, sound = await self.until("play")
        self.assertEqual((news["rate"], len(sound)), (16000, 3200))
        await asyncio.sleep(0.1)
        # It is over when the phone says so, not when it was sent.
        self.assertIs(self.s.conversation.state, State.SPEAKING)
        await self.say(played=news["play"])
        session.emit(TurnDone())
        await self.until("state", "listening")
        await self.say(speech="Dzięki, to wszystko.", age=1.0)
        await self.until("state", "waiting")
        self.assertTrue(session.closed)

    async def test_stop_silences_the_phone(self):
        await self.connect()
        await self.say(speech="Hej Claude, opowiedz bajkę", age=1.0)
        await self.until("state", "thinking")
        self.sessions[0].emit(Sentence("Dawno, dawno temu."))
        await self.until("play")
        await self.say(speech="Stop.", age=0.1)
        await self.until("hush")
        await self.until("state", "listening")

    async def test_its_own_voice_from_the_loudspeaker_does_not_cut_it_off(self):
        await self.connect()
        await self.say(speech="Hej Claude, opowiedz bajkę", age=1.0)
        await self.until("state", "thinking")
        self.sessions[0].emit(Sentence("Dawno, dawno temu żył sobie król."))
        await self.until("play")
        await self.say(started=True)
        await asyncio.sleep(0.9)
        await self.say(speech="dawno temu żył sobie król", age=0.9)
        await asyncio.sleep(0.05)
        self.assertIs(self.s.conversation.state, State.SPEAKING)
        self.assertFalse(self.s.speaker.playing.done())

    async def test_what_did_not_wake_it_is_answered_with_the_state(self):
        """Or a phone that thinks it did would go on sending what it hears."""
        await self.connect()
        await self.until("state", "waiting")
        await self.say(speech="to nie było do ciebie", age=1.0)
        await self.until("state", "waiting")
        self.assertEqual(self.sessions, [])

    async def test_nobody_but_the_phone(self):
        self.phone = "100.64.0.1"
        with self.assertLogs("voice", "WARNING"):
            await self.connect()
            await self.closed(self.reader)
        self.assertIsNone(self.s.speaker.writer)

    async def test_when_the_phone_goes_the_conversation_ends(self):
        await self.connect()
        await self.say(speech="Hej Claude, opowiedz bajkę", age=1.0)
        await self.until("state", "thinking")
        self.sessions[0].emit(Sentence("Dawno, dawno temu."))
        await self.until("play")
        self.writer.close()
        await asyncio.sleep(0.05)
        self.assertIs(self.s.conversation.state, State.WAITING)
        self.assertTrue(self.sessions[0].closed)
        await self.connect()
        await self.until("state", "waiting")

    async def test_a_phone_that_comes_back_replaces_its_old_line(self):
        await self.connect()
        await self.until("state", "waiting")
        old = self.reader
        await self.connect()
        await self.until("state", "waiting")
        await self.closed(old)
        await self.say(speech="Hej Claude.", age=1.0)
        await self.until("state", "listening")

    async def test_rubbish_ends_the_line_and_not_the_service(self):
        for rubbish in (b"\xff\n", b"[]\n", b'{"speech": "x"}\n', b'{"speech": "x", "age": "y"}\n'):
            await self.connect()
            await self.until("state", "waiting")
            with self.assertLogs("voice", "WARNING"):
                self.writer.write(rubbish)
                await self.closed(self.reader)
        await self.connect()
        await self.until("state", "waiting")

    async def test_one_conversation_per_time_the_desktop_is_off(self):
        await self.connect("p1")
        await self.until("state", "waiting")
        self.s.history.add("you", "przed")
        await self.connect("p1")
        await self.until("state", "waiting")
        self.assertEqual((self.memory.boot, len(self.s.history.entries)), ("p1", 1))
        await self.connect("p2")
        await self.until("state", "waiting")
        self.assertEqual((self.memory.boot, len(self.s.history.entries)), ("p2", 0))

    async def test_switched_off_stays_off(self):
        self.s.handle(Off())
        await self.connect()
        await self.until("state", "off")
        self.writer.close()
        await asyncio.sleep(0.05)
        self.assertIs(self.s.conversation.state, State.OFF)


class NoScreen(unittest.IsolatedAsyncioTestCase):
    async def test_no_tool_that_needs_the_desktop(self):
        home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        programs = self.enterContext(mock.patch("shutil.which"))
        programs.side_effect = lambda name: f"/bin/{name}"
        names = {}
        for desktop in (True, False):
            chosen = options(home, "sonnet", desktop=desktop)
            session = Session(print, chosen, SimpleNamespace(model=home / "model"), desktop=desktop)
            session.task.cancel()
            names[desktop] = {tool.name for tool in session.tools()}, set(chosen.mcp_servers)
            words = chosen.system_prompt["append"]
            self.assertNotRegex(words, r"\{\w+\}")
            for word in ("screenshot", "window_act", "`mouse`", "hidden_desktop", "`draw`", "niri"):
                (self.assertIn if desktop else self.assertNotIn)(word, words)
            (self.assertNotIn if desktop else self.assertIn)("wake-desktop", words)
        self.assertEqual(names[False], ({"use_model"}, {"voice"}))
        self.assertLess(names[False][0], names[True][0])
        self.assertIn("hidden_desktop", names[True][1])
