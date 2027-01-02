"""The phone at the other end: its microphone and ears, and its speaker.

The phone turns speech into text by itself (phone/voice_phone.py) and sends nothing but
what follows "hej Claude". It gets back the state and the sound of the answer.

On the line are JSON objects, one per line. One with `bytes` is followed by that many
bytes of sound. From the phone: `hello`, `started`, `speech` with `age`, `played`,
`alive`. To the phone: `state`, `play` with `rate`, `hush`, `alive`.
"""

import asyncio
import contextlib
import json
import logging
from pathlib import Path

import numpy as np

from . import conversation as c
from .history import History
from .service import Service

log = logging.getLogger("voice")
PORT = 8765
# The phone says that it is there three times in this long.
GONE_SECONDS = 45
# How long past its length a sound may take before it counts as lost.
LATE_SECONDS = 10


async def address(*name: str) -> str | None:
    """The address in the tailnet, of this machine or of another one."""
    process = await asyncio.create_subprocess_exec(
        "tailscale", "ip", "-4", *name, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL
    )
    out, _ = await process.communicate()
    return out.decode().strip() or None


class PhoneSpeaker:
    def __init__(self):
        self.writer = None
        self.number = 0
        self.playing: asyncio.Future | None = None

    def send(self, sound: bytes = b"", **news):
        if self.writer:
            self.writer.write(json.dumps(news, ensure_ascii=False).encode() + b"\n" + sound)

    async def play(self, samples: np.ndarray, rate: int):
        if not self.writer:
            return
        self.number += 1
        self.playing = asyncio.get_running_loop().create_future()
        sound = samples.astype("<i2").tobytes()
        self.send(sound, play=self.number, rate=rate, bytes=len(sound))
        with contextlib.suppress(TimeoutError):
            await asyncio.wait_for(self.playing, len(samples) / rate + LATE_SECONDS)

    def played(self, number: int | None = None):
        """This sound is over; without a number, whichever it is."""
        if self.playing and not self.playing.done() and number in (None, self.number):
            self.playing.set_result(None)

    def hush(self):
        if self.playing and not self.playing.done():
            self.send(hush=True)
            self.played()


class Elsewhere:
    """The microphone and the ears are in the phone, which follows the state."""

    def switch(self, on: bool):
        pass

    def reset(self):
        pass


class PhoneService(Service):
    def __init__(self, name: str, mouth, new_session, memory, history: Path, find=address, port: int = PORT):
        super().__init__(Elsewhere(), mouth, new_session, History(history, ""), Elsewhere(), PhoneSpeaker())
        self.conversation.speakers = True
        self.name = name
        self.memory = memory
        self.find = find
        self.port = port

    async def listen(self):
        """Only on the address in the tailnet, which may come after this service."""
        while not (mine := await self.find()):
            await asyncio.sleep(5)
        server = await asyncio.start_server(self.answer_phone, mine, self.port)
        self.port = server.sockets[0].getsockname()[1]
        log.info("waiting for %s", self.name)
        async with server:
            await server.serve_forever()

    def tell(self, **more):
        super().tell(**more)
        if "entry" not in more:
            self.speaker.send(state=self.conversation.state.value)

    async def answer_phone(self, reader, writer):
        # WireGuard vouches for the address, so it says which machine this is.
        if writer.get_extra_info("peername")[0] != await self.find(self.name):
            log.warning("turned away a connection that is not from %s", self.name)
            writer.close()
            return
        try:
            async with asyncio.timeout(GONE_SECONDS):
                period = str(json.loads(await reader.readline())["hello"])
            self.hang_up()
            self.begin(period)
            self.speaker.writer = writer
            log.info("the phone listens")
            self.tell()
            while True:
                async with asyncio.timeout(GONE_SECONDS):
                    line = await reader.readline()
                if not line or self.speaker.writer is not writer:
                    break
                if not isinstance(news := json.loads(line), dict):
                    raise ValueError
                self.news(news)
        except (OSError, TimeoutError, ValueError, KeyError, TypeError, AttributeError) as error:
            log.warning("the line to the phone broke: %s", type(error).__name__)
        finally:
            if self.speaker.writer is writer:
                self.hang_up()
                log.info("the phone is gone")
            writer.close()

    def begin(self, period: str):
        """One conversation lasts from one time the desktop goes off to the next."""
        if period != self.memory.boot:
            self.memory.boot = period
            self.history = History(self.history.path, period)

    def news(self, news: dict):
        if "started" in news:
            self.handle(c.SpeechStarted())
        elif "speech" in news:
            self.heard(str(news["speech"]), asyncio.get_running_loop().time() - float(news["age"]))
            # Also when nothing changed: the phone may think that it woke us.
            self.tell()
        elif "played" in news:
            self.speaker.played(news["played"])
        elif "alive" in news:
            self.speaker.send(alive=True)

    def hang_up(self):
        if writer := self.speaker.writer:
            self.speaker.writer = None
            writer.close()
        self.speaker.played()
        if self.conversation.state not in (c.State.OFF, c.State.WAITING):
            self.handle(c.Off())
            self.handle(c.On())
