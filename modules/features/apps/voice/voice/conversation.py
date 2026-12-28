"""The conversation as a state machine: events in, actions out.

No audio, clock or network here, so every rule can be tested in a line or two.
"""

import enum
import re
from collections import deque
from dataclasses import dataclass, field

from .phrases import Kind, parse

IDLE_SECONDS = 30
# Longer than any single piece of speech (ears.LONGEST_SECONDS). A timer waits
# this much longer once speech began, instead of for good: a headset that is
# switched off may start a piece and never end it.
SPEECH_SECONDS = 30
CONFIRM_SECONDS = 15
# Added to the pause that ends a piece of speech (ears.PAUSE_SECONDS), this
# gives the 1.2 s of silence that end a question.
QUESTION_SECONDS = 0.8
# How often a long wait gets a sound, so silence never means "it broke".
STILL_SECONDS = 8


class State(enum.Enum):
    OFF = "off"
    WAITING = "waiting"
    LISTENING = "listening"
    THINKING = "thinking"
    SPEAKING = "speaking"
    CONFIRMING = "confirming"


# --- events


@dataclass(frozen=True)
class SpeechStarted:
    pass


@dataclass(frozen=True)
class Speech:
    text: str
    # It began while Claude was talking, so it may be Claude's own voice.
    overlap: bool = False


@dataclass(frozen=True)
class Timeout:
    name: str


@dataclass(frozen=True)
class Sentence:
    text: str


@dataclass(frozen=True)
class Spoken:
    pass


@dataclass(frozen=True)
class TurnDone:
    pass


@dataclass(frozen=True)
class Ask:
    id: str
    text: str


@dataclass(frozen=True)
class Failed:
    text: str


@dataclass(frozen=True)
class Off:
    pass


@dataclass(frozen=True)
class On:
    pass


# --- actions


@dataclass(frozen=True)
class Play:
    sound: str


@dataclass(frozen=True)
class Send:
    text: str


@dataclass(frozen=True)
class Say:
    text: str


@dataclass(frozen=True)
class Hush:
    pass


@dataclass(frozen=True)
class Interrupt:
    pass


@dataclass(frozen=True)
class Answer:
    id: str
    allowed: bool


@dataclass(frozen=True)
class StartTimer:
    name: str
    seconds: float


@dataclass(frozen=True)
class CancelTimer:
    name: str


@dataclass(frozen=True)
class Open:
    resume: bool


@dataclass(frozen=True)
class Close:
    pass


TIMERS = ("idle", "question", "confirm", "still")


@dataclass
class Conversation:
    state: State = State.WAITING
    # What is still to be said, in order: sentences and questions about tools.
    queue: deque = field(default_factory=deque)
    question: list[str] = field(default_factory=list)
    asked: Ask | None = None
    turn_done: bool = True
    talking: bool = False
    said: str = ""
    out: list = field(default_factory=list)

    def handle(self, event) -> list:
        self.out = []
        match event:
            case Off():
                if self.state is not State.OFF:
                    self._close()
                    self.state = State.OFF
            case On():
                if self.state is State.OFF:
                    self.state = State.WAITING
            case _ if self.state is State.OFF:
                pass
            case Speech():
                self._heard(event)
            case SpeechStarted():
                self._started()
            case _ if self.state is State.WAITING:
                # Late news from a conversation that is over.
                if isinstance(event, Ask):
                    self.out.append(Answer(event.id, False))
            case Timeout(name):
                self._timeout(name)
            case Spoken():
                self._spoken()
            case Ask() if self.turn_done:
                # From a turn that was stopped a moment ago.
                self.out.append(Answer(event.id, False))
            case Ask():
                self._queue(event)
            case Sentence() if not self.turn_done:
                self._queue(event)
            case TurnDone():
                self.turn_done = True
                self._next()
            case Failed(text):
                self.turn_done = True
                self._queue(Sentence(text))
        return self.out

    # --- hearing

    def _started(self):
        if self.state is State.LISTENING:
            if self.question:
                self._start("question", SPEECH_SECONDS)
            else:
                self._start("idle", SPEECH_SECONDS + IDLE_SECONDS)
        elif self.state is State.CONFIRMING:
            self._start("confirm", SPEECH_SECONDS + CONFIRM_SECONDS)

    def _heard(self, speech: Speech):
        heard = parse(speech.text)
        if self.state is State.WAITING:
            if heard.kind is Kind.WAKE:
                self._open(resume=False)
                self._question(heard.rest)
        elif self.state is State.LISTENING:
            if speech.overlap and self._echo(speech.text):
                return self._question("")
            self._question(heard.rest if heard.kind is Kind.WAKE else speech.text)
        elif heard.kind is Kind.CLOSE:
            self._close()
        elif heard.kind is Kind.STOP:
            self._stop()
        elif self.state is State.CONFIRMING:
            self._confirm(heard.kind, speech)

    def _echo(self, text: str) -> bool:
        """Claude's own last words, from a speaker or a loud headset."""
        heard = re.findall(r"\w+", text.lower())
        said = set(re.findall(r"\w+", self.said.lower()))
        return bool(heard) and sum(word in said for word in heard) >= 0.6 * len(heard)

    def _question(self, text: str):
        """A piece of a question; the silence after it decides whether more comes."""
        kind = parse(text).kind
        if kind is Kind.CLOSE:
            # "Kup mleko i chleb. To wszystko." ends the order, not the talk.
            if not self.question or re.search(r"dzi[ęe]?k|koniec", text.lower()):
                return self._close()
            text = ""
        elif kind is Kind.STOP:
            self.question = []
            text = ""
        elif kind is Kind.RESUME and not self.question:
            self.out.append(Close())
            return self._open(resume=True)
        if text:
            self.question.append(text)
        if self.question:
            self._start("question", QUESTION_SECONDS)
        else:
            self._start("idle", IDLE_SECONDS)

    def _confirm(self, kind: Kind, speech: Speech):
        if speech.overlap or not speech.text.strip():
            self._start("confirm", CONFIRM_SECONDS)
        else:
            self._answer(kind is Kind.YES)

    # --- time

    def _timeout(self, name: str):
        if name == "question" and self.state is State.LISTENING and self.question:
            self.out.append(Play("thinking"))
            self.out.append(Send(" ".join(self.question)))
            self.question = []
            self.turn_done = False
            self._think()
        elif name == "idle" and self.state is State.LISTENING:
            self._close()
        elif name == "confirm" and self.state is State.CONFIRMING:
            self._answer(False)
        elif name == "still" and self.state is State.THINKING:
            self.out.append(Play("thinking"))
            self._think()

    # --- talking

    def _queue(self, item):
        self.queue.append(item)
        self._next()

    def _next(self):
        """Say what is next, unless something is being said or asked."""
        if self.talking or self.asked:
            return
        if self.queue:
            item = self.queue.popleft()
            if isinstance(item, Ask):
                self.asked = item
            self._cancel("still", "idle", "question")
            self.state = State.SPEAKING
            self.talking = True
            self.question = []
            self.said = item.text
            self.out.append(Say(item.text))
        elif self.turn_done and self.state is not State.LISTENING:
            self._listen()
        elif self.state is State.SPEAKING:
            self._think()

    def _spoken(self):
        if not self.talking:
            return
        self.talking = False
        if self.asked:
            self.state = State.CONFIRMING
            self.out.append(Play("listening"))
            self._start("confirm", CONFIRM_SECONDS)
        else:
            self._next()

    def _answer(self, allowed: bool):
        self._cancel("confirm")
        self.out.append(Answer(self.asked.id, allowed))
        self.out.append(Play("thinking"))
        self.asked = None
        self._think()
        self._next()

    # --- moving between states

    def _open(self, resume: bool):
        self.out += [Open(resume), Play("listening")]
        self.turn_done = True
        self.question = []
        self.state = State.LISTENING
        self._start("idle", IDLE_SECONDS)

    def _listen(self):
        self._cancel("still")
        self.state = State.LISTENING
        self.out.append(Play("listening"))
        self._start("idle", IDLE_SECONDS)

    def _think(self):
        self.state = State.THINKING
        self._start("still", STILL_SECONDS)

    def _drop(self):
        """Forget everything unsaid; whatever still waits for a yes gets a no."""
        waiting = [self.asked] if self.asked else []
        waiting += [item for item in self.queue if isinstance(item, Ask)]
        self.out += [Answer(ask.id, False) for ask in waiting]
        self.asked = None
        self.queue.clear()
        self.question = []
        if self.talking:
            self.talking = False
            self.out.append(Hush())

    def _stop(self):
        self._drop()
        self._cancel("confirm")
        if not self.turn_done:
            self.out.append(Interrupt())
        self.turn_done = True
        self._listen()

    def _close(self):
        self._drop()
        if self.state not in (State.WAITING, State.OFF):
            self._cancel(*TIMERS)
            self.out += [Play("off"), Close()]
        self.turn_done = True
        self.state = State.WAITING

    def _start(self, name: str, seconds: float):
        self.out.append(StartTimer(name, seconds))

    def _cancel(self, *names: str):
        self.out += [CancelTimer(name) for name in names]
