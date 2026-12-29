"""Wires the parts together: one loop that feeds the conversation and does what it says."""

import asyncio
import logging
import os
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from . import conversation as c
from .audio import SOUND_RATE, SOUNDS, Microphone, Speaker

log = logging.getLogger("voice")
# Sound still leaves the headset for a moment after the player is done.
ECHO_SECONDS = 0.3


class Service:
    def __init__(self, ears, mouth, new_session, microphone=None, speaker=None):
        self.ears = ears
        self.mouth = mouth
        self.new_session = new_session
        self.microphone = microphone or Microphone()
        self.speaker = speaker or Speaker()
        self.conversation = c.Conversation()
        self.session = None
        self.timers: dict[str, asyncio.TimerHandle] = {}
        self.sounds = asyncio.Queue()
        self.made: dict[str, asyncio.Future] = {}
        # The sentence being said, a new object for each one, or None.
        self.saying = None
        self.quiet_since = 0.0
        self.hearing = ThreadPoolExecutor(1)
        self.making = ThreadPoolExecutor(1)
        self.tasks = set()

    # --- events in

    def handle(self, event):
        if isinstance(event, (c.Sentence, c.Ask, c.Failed)):
            self.make(event.text)
        before = self.conversation.state
        actions = self.conversation.handle(event)
        after = self.conversation.state
        if after is not before:
            # The only thing about a conversation that reaches the journal.
            log.info("%s -> %s", before.value, after.value)
        for action in actions:
            self.act(action)

    async def listen(self):
        loop = asyncio.get_running_loop()
        pieces = asyncio.Queue()
        self.spawn(self.understand(pieces))
        async for frame in self.microphone.frames():
            started, ended = self.ears.feed(frame)
            for piece in ended:
                pieces.put_nowait((piece.samples, loop.time() - piece.age))
            if started:
                pieces.put_nowait((None, 0))

    async def understand(self, pieces: asyncio.Queue):
        """In order, so that a new start never overtakes the text before it."""
        loop = asyncio.get_running_loop()
        while True:
            samples, began = await pieces.get()
            if samples is None:
                self.handle(c.SpeechStarted())
                continue
            text = await loop.run_in_executor(self.hearing, self.ears.transcribe, samples)
            overlap = self.saying is not None or began < self.quiet_since + ECHO_SECONDS
            self.handle(c.Speech(text, overlap))

    # --- actions out

    def act(self, action):
        match action:
            case c.Play(sound):
                self.sounds.put_nowait((SOUNDS[sound], SOUND_RATE))
            case c.Say(text):
                self.saying = object()
                self.sounds.put_nowait((self.make(text), self.saying))
                self.made.pop(text)
            case c.Hush():
                self.hush()
            case c.StartTimer(name, seconds):
                self.cancel(name)
                self.timers[name] = asyncio.get_running_loop().call_later(
                    seconds, self.handle, c.Timeout(name)
                )
            case c.CancelTimer(name):
                self.cancel(name)
            case c.Open(resume):
                self.session = self.new_session(self.emitter(), resume)
            case c.Send(text):
                self.session.send(text)
            case c.Interrupt():
                self.spawn(self.session.interrupt())
            case c.Answer(key, allowed):
                if self.session:
                    self.session.answer(key, allowed)
            case c.Close():
                if self.session:
                    self.spawn(self.session.close())
                self.session = None
                self.made.clear()

    def emitter(self):
        """Events of a session that was closed since are dropped."""

        def emit(event):
            if self.session is not None and self.session.emit is emit:
                self.handle(event)

        return emit

    def cancel(self, name: str):
        if timer := self.timers.pop(name, None):
            timer.cancel()

    def spawn(self, work):
        task = asyncio.create_task(work)
        self.tasks.add(task)
        task.add_done_callback(self.finished)

    def finished(self, task):
        self.tasks.discard(task)
        if not task.cancelled() and task.exception():
            # Better a restart by systemd than a service that is half dead.
            log.error("stopping: %s", type(task.exception()).__name__)
            if not self.broken.done():
                self.broken.set_result(None)

    # --- the voice

    def make(self, text: str) -> asyncio.Future:
        """Starts on the sound of a sentence while the one before is being said."""
        if text not in self.made:
            loop = asyncio.get_running_loop()
            self.made[text] = loop.run_in_executor(self.making, self.mouth.synthesize, text)
        return self.made[text]

    async def talk(self):
        while True:
            sound, extra = await self.sounds.get()
            if isinstance(extra, int):
                await self.speaker.play(sound, extra)
                continue
            samples = await sound
            if self.saying is extra:
                await self.speaker.play(samples, self.mouth.rate)
            # Not after a hush, which may already be followed by a new sentence.
            if self.saying is extra:
                self.saying = None
                self.quiet_since = asyncio.get_running_loop().time()
                self.handle(c.Spoken())

    def hush(self):
        self.saying = None
        self.quiet_since = asyncio.get_running_loop().time()
        self.speaker.hush()

    # --- the `voice` command

    async def answer_command(self, reader, writer):
        word = (await reader.readline()).decode().strip()
        if word in ("on", "off"):
            self.handle(c.On() if word == "on" else c.Off())
            self.microphone.switch(word == "on")
            self.ears.reset()
        writer.write(f"{self.conversation.state.value}\n".encode())
        await writer.drain()
        writer.close()

    async def run(self, socket: Path):
        self.broken = asyncio.get_running_loop().create_future()
        socket.unlink(missing_ok=True)
        server = await asyncio.start_unix_server(self.answer_command, socket)
        os.chmod(socket, 0o600)
        self.spawn(self.listen())
        self.spawn(self.talk())
        log.info("ready")
        try:
            await self.broken
        finally:
            server.close()


async def serve(socket: Path, models: Path):
    from .brain import Session, options
    from .ears import Ears
    from .mouth import Mouth

    started = time.monotonic()
    home = Path.home()
    state = Path(os.environ.get("XDG_STATE_HOME") or home / ".local/state") / "voice/last-session"

    # The user chose to be asked about nothing. VOICE_ASK=1 brings the questions back.
    asks = os.environ.get("VOICE_ASK") == "1"
    previous = None

    def new_session(emit, resume: bool):
        """A wake always opens a new one first, so that is when "the last one" is known."""
        nonlocal previous
        if not resume:
            previous = state.read_text() if state.is_file() else None
        last = previous if resume else None
        return Session(emit, options(home, os.environ.get("VOICE_MODEL", "sonnet"), last, asks), state)

    service = Service(Ears(models), Mouth(models), new_session)
    log.info("models loaded in %.1f s", time.monotonic() - started)
    await service.run(socket)
    raise SystemExit(1)
