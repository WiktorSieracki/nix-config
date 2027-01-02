"""Wires the parts together: one loop that feeds the conversation and does what it says."""

import asyncio
import contextlib
import json
import logging
import os
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from . import conversation as c
from . import draw
from .audio import SOUND_RATE, SOUNDS, Microphone, Speaker
from .history import History

log = logging.getLogger("voice")
# Sound still leaves the headset for a moment after the player is done.
ECHO_SECONDS = 0.3
# A bar that hangs is let go when this much waits for it.
MOST_UNREAD = 4 * 1024 * 1024


class Service:
    def __init__(self, ears, mouth, new_session, history: History, microphone=None, speaker=None):
        self.ears = ears
        self.mouth = mouth
        self.new_session = new_session
        self.microphone = microphone or Microphone()
        self.speaker = speaker or Speaker()
        self.conversation = c.Conversation()
        self.history = history
        # The entry of Claude's answer that is being written down, and its last sentence
        # if that was silenced: it may be said again.
        self.answering: int | None = None
        self.silenced = None
        self.said = None
        # The bars that show all this, one per noctalia.
        self.watchers: set[asyncio.StreamWriter] = set()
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
        if isinstance(event, (c.Sentence, c.Ask, c.Failed)) and not self.conversation.silent:
            self.make(event.text)
        before = self.conversation.state
        actions = self.conversation.handle(event)
        after = self.conversation.state
        if after is not before:
            # The only thing about a conversation that reaches the journal.
            log.info("%s -> %s", before.value, after.value)
            self.tell()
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
            self.heard(await loop.run_in_executor(self.hearing, self.ears.transcribe, samples), began)

    def heard(self, text: str, began: float):
        overlap = self.saying is not None or began < self.quiet_since + ECHO_SECONDS
        self.handle(c.Speech(text, overlap))

    # --- actions out

    def act(self, action):
        match action:
            case c.Play(sound):
                self.sounds.put_nowait((SOUNDS[sound], SOUND_RATE))
            case c.Say(text):
                self.write_down(text)
                self.saying = object()
                self.sounds.put_nowait((self.make(text), self.saying))
                self.made.pop(text)
            case c.Write(text):
                self.write_down(text, "\n")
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
            case c.Send(text, typed):
                self.session.send(text, typed)
                if text.startswith(c.CUT_IN) and not typed:
                    text = text.partition("]\n")[2]
                if not typed:  # That is there since Enter.
                    self.tell(entry=self.history.add("you", text))
                self.answering = None
            case c.Interrupt():
                self.spawn(self.session.interrupt())
            case c.Answer(key, allowed):
                if self.session:
                    self.session.answer(key, allowed)
            case c.Close():
                if self.session:
                    self.spawn(self.session.close())
                self.session = None
                self.answering = None
                self.made.clear()

    def write_down(self, text: str, between: str = " "):
        """What Claude says or writes, one entry per answer."""
        again = self.answering and self.silenced == text
        self.said, self.silenced = text, None
        if again:
            return
        if self.answering:
            entry = self.history.more(self.answering, between + text)
        else:
            entry = self.history.add("claude", text)
        self.answering = entry["id"]
        self.tell(entry=entry)

    def typed(self, text: str):
        """From the bar. It is in the history at once, also when it has to wait."""
        if text := text.strip():
            self.tell(entry=self.history.add("you", text))
            self.handle(c.Written(text))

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
        self.silenced = self.said
        self.quiet_since = asyncio.get_running_loop().time()
        self.speaker.hush()

    # --- the `voice` command

    async def answer_command(self, reader, writer):
        word = (await reader.readline()).decode(errors="replace").strip()
        if word == "watch":
            return await self.watch(reader, writer)
        if word == "erase":
            await draw.erase()
        if word in ("on", "off"):
            self.handle(c.On() if word == "on" else c.Off())
            self.microphone.switch(word == "on")
            self.ears.reset()
        writer.write(f"{self.conversation.state.value}\n".encode())
        await writer.drain()
        writer.close()

    # --- the bar

    def tell(self, **more):
        """One line of JSON to every bar: how things are, and what is new."""
        news = {"state": self.conversation.state.value, "drawings": draw.count(), **more}
        for writer in list(self.watchers):
            self.write(writer, news)

    def write(self, writer, news: dict):
        if writer.transport.get_write_buffer_size() > MOST_UNREAD:
            self.watchers.discard(writer)
            writer.transport.abort()
            return
        writer.write(json.dumps(news, ensure_ascii=False).encode() + b"\n")

    async def watch(self, reader, writer):
        """`watch` stays connected. It may say `erase`, or `write` and a JSON string."""
        self.watchers.add(writer)
        try:
            self.write(
                writer,
                {
                    "state": self.conversation.state.value,
                    "drawings": draw.count(),
                    "entries": self.history.entries,
                },
            )
            async for line in reader:
                word, _, rest = line.partition(b" ")
                if word.strip() == b"erase":
                    await draw.erase()
                elif word == b"write":
                    self.typed(str(json.loads(rest)))
        except (OSError, ValueError):
            pass  # The bar went away.
        finally:
            self.watchers.discard(writer)
            with contextlib.suppress(OSError):
                writer.close()

    async def run(self, socket: Path):
        self.broken = asyncio.get_running_loop().create_future()
        socket.unlink(missing_ok=True)
        draw.changed = self.tell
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
    from .brain import Memory, Session, options
    from .mouth import Mouth

    started = time.monotonic()
    home = Path.home()
    state = Path(os.environ.get("XDG_STATE_HOME") or home / ".local/state") / "voice"

    # The user chose to be asked about nothing. VOICE_ASK=1 brings the questions back.
    asks = os.environ.get("VOICE_ASK") == "1"
    # Set on the server: its ears and its speaker are this phone, and there is no screen.
    phone = os.environ.get("VOICE_PHONE")
    memory = Memory(state, Path(os.environ.get("VOICE_BOOT_ID", "/proc/sys/kernel/random/boot_id")))

    def new_session(emit, before: bool):
        """A wake goes on with the last conversation since the computer was started."""
        last = memory.before if before else memory.last
        chosen = options(home, os.environ.get("VOICE_MODEL", "sonnet"), last, asks, desktop=not phone)
        return Session(emit, chosen, memory, desktop=not phone)

    if phone:
        from .phone import PhoneService

        # No panel shows the history there, so it does not reach the disk.
        history = Path(os.environ["XDG_RUNTIME_DIR"]) / "voice-history.jsonl"
        service = PhoneService(phone, Mouth(models), new_session, memory, history)
    else:
        from .ears import Ears

        service = Service(Ears(models), Mouth(models), new_session, History(state / "history.jsonl", memory.boot))
    log.info("models loaded in %.1f s", time.monotonic() - started)
    await service.run(socket)
    raise SystemExit(1)
