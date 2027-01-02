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
# Reading a question and typing the answer takes longer than saying it.
TYPED_CONFIRM_SECONDS = 120
# Added to the pause that ends a piece of speech (ears.PAUSE_SECONDS), this
# gives the 1.2 s of silence that end a question.
QUESTION_SECONDS = 0.8
# How long an answer is held back because the user seems to be speaking. Most
# remarks are shorter, and a noise without an end must not silence it for good.
HOLD_SECONDS = 10
# How often a long wait gets a sound, so silence never means "it broke".
STILL_SECONDS = 8


# Speech this long while Claude talks makes it fall silent. The detector holds on
# for ears.PAUSE_SECONDS after a sound, so a cough stays below this.
CUT_SECONDS = 0.7
# Said while listening, not to take the word.
NODS = {
    "tak", "no", "okej", "ok", "okay", "dobra", "dobrze", "jasne", "rozumiem",
    "yeah", "super", "spoko", "fajnie",
}  # fmt: skip
# "Mhm" has no spelling: Parakeet writes Uh-huh, Mm, MKM, Oh, Ага, Эх.
HUM = re.compile(r"[mhkмх]+|[aeouyаэоу]*[mhмхг]*[aeouyаэоу]?[mhмх]*")


class State(enum.Enum):
    OFF = "off"
    WAITING = "waiting"
    LISTENING = "listening"
    THINKING = "thinking"
    SPEAKING = "speaking"
    CONFIRMING = "confirming"


# Said when the user ends the conversation. Not by Claude: that would take seconds.
BYE = "Na razie!"
# Tells Claude, and not the user, where the user cut in.
CUT_IN = "[I cut in while you were saying: "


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
class Written:
    """Typed in the bar. The answer is written there too, and nothing is said."""

    text: str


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
    typed: bool = False


@dataclass(frozen=True)
class Remark:
    """Said while Claude works: it goes into the work and stops nothing."""

    text: str


@dataclass(frozen=True)
class Write:
    """Instead of saying it."""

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


def _only_the_order(text: str) -> bool:
    """ "Kup mleko i chleb. To wszystko." ends the order, not the talk."""
    return not re.search(r"dzi[ęe]?k|koniec", text.lower())


def _nod(text: str) -> bool:
    """Nothing but nods and hums, or nothing at all."""
    return all(word in NODS or HUM.fullmatch(word) for word in re.findall(r"\w+", text.lower()))


def _means_something(text: str) -> bool:
    """Is it worth telling Claude, who is working? A noise comes out as a hum or one word."""
    words = re.findall(r"\w+", text.lower())
    return len(words) > 1 and any(len(word) > 2 and not _nod(word) for word in words)


TIMERS = ("idle", "question", "confirm", "still", "cut")


@dataclass
class Conversation:
    state: State = State.WAITING
    # What is still to be said, in order: sentences and questions about tools.
    queue: deque = field(default_factory=deque)
    question: list[str] = field(default_factory=list)
    asked: Ask | None = None
    turn_done: bool = True
    talking: bool = False
    # The last two sentences, and the one that was silenced because the user
    # seems to be cutting in.
    said: list[str] = field(default_factory=list)
    held: Sentence | None = None
    # Where the user cut in, for Claude to know what was heard.
    cut: str = ""
    # It hears itself: speakers instead of a headset.
    echoes: bool = False
    # What waits for its turn, and whether it was typed.
    pending: deque = field(default_factory=deque)
    # The turn that runs was typed: its answer makes no sound. Then the state is
    # `rest` again, so typing neither wakes the assistant nor switches it on.
    silent: bool = False
    rest: State = State.LISTENING
    # The user said the wake phrase meanwhile and waits for a sound.
    called: bool = False
    # While Claude works: somebody began to speak, and it was with the name.
    hearing: bool = False
    named: bool = False
    # The user said goodbye. It counts once nothing else follows, and after the
    # answer that is on its way.
    bye: bool = False
    # BYE is being said; the conversation itself is over.
    leaving: bool = False
    out: list = field(default_factory=list)

    def handle(self, event) -> list:
        self.out = []
        match event:
            case Written(text):
                self._written(text)
            case Off() if self.silent:
                self.rest = State.OFF
                self.pending = deque(item for item in self.pending if item[1])
            case On() if self.silent and self.rest is State.OFF:
                self.rest = State.WAITING
            case Speech() if self.silent and self.rest is not State.LISTENING:
                self._called(event)
            case SpeechStarted() if self.silent and self.rest is not State.LISTENING:
                pass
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
        if self.pending and self.turn_done and not (
            self.talking or self.asked or self.held or self.queue or self.question or self.hearing
        ):
            self._send_pending()
        return self.out

    # --- typing

    def _written(self, text: str):
        kind = parse(text).kind
        if self.leaving and kind is Kind.STOP:
            self._close()
        elif self.asked:
            if self.talking:
                self.talking = False
                self.out.append(Hush())
            self._answer(kind is Kind.YES)
        elif kind is Kind.STOP:
            self._stop_typed()
        else:
            self.pending.append((text, True))

    def _stop_typed(self):
        """The only way to stop it while the microphone is off."""
        self.pending.clear()
        if self.turn_done and not self.talking and not self.held:
            return
        silent = self.silent
        self._drop()
        self._cancel("confirm", "cut", "still")
        if not self.turn_done:
            self.out.append(Interrupt())
        self.turn_done = True
        if not silent:
            self.rest = State.LISTENING
        self._settle()

    def _send_pending(self):
        text, typed = self.pending.popleft()
        if self.state in (State.WAITING, State.OFF):
            self.rest, self.called = self.state, False
            self.out.append(Open(False))
            self.said = []
            self.echoes = False
        elif not self.silent:
            self.rest = State.LISTENING
        self._cancel("idle", "question", "still")
        self.turn_done = False
        self.silent = typed
        self.out.append(Send(text, typed))
        if typed:
            self.state = State.THINKING
        else:
            self._think()

    def _called(self, speech: Speech):
        """The wake phrase, while the answer to something typed is on its way."""
        heard = parse(speech.text)
        if self.rest is State.WAITING and heard.kind is Kind.WAKE:
            self.rest, self.called = State.LISTENING, True
            self.out.append(Play("thinking"))
            if heard.rest:
                self.pending.append((heard.rest, False))

    def _settle(self):
        """After a typed turn: back to how it was."""
        self.silent = False
        if self.rest is State.LISTENING:
            self._listen(sound=self.called)
            self.called = False
        else:
            self._cancel(*TIMERS)
            self.out.append(Close())
            self.state = self.rest

    # --- hearing

    def _started(self):
        if self.state is State.LISTENING:
            if self.question or self.bye:
                self._start("question", SPEECH_SECONDS)
            else:
                self._start("idle", SPEECH_SECONDS + IDLE_SECONDS)
        elif self.state is State.CONFIRMING:
            self._start("confirm", SPEECH_SECONDS + CONFIRM_SECONDS)
        elif self.state is State.THINKING:
            self.hearing = True
            self._start("question", HOLD_SECONDS)
        elif self.talking and not self.asked and not self.echoes and not self.leaving:
            self._start("cut", CUT_SECONDS)

    def _heard(self, speech: Speech):
        heard = parse(speech.text)
        if self.leaving:
            if heard.kind is Kind.STOP:
                return self._close()
            if heard.kind is not Kind.WAKE:
                return
            self._drop()
            self.state = State.WAITING
        if self.state is State.WAITING:
            if heard.kind is Kind.WAKE:
                self._open(resume=False)
                self._question(heard.rest)
        elif self.state is State.LISTENING:
            if speech.overlap and self._echo(speech.text):
                return self._question("")
            self._question(heard.rest if heard.kind is Kind.WAKE else speech.text)
        elif heard.kind is Kind.STOP:
            self._stop()
        elif self.state is State.THINKING and not (heard.kind is Kind.GOODBYE and speech.overlap):
            self._remark(heard, speech)
        elif heard.kind is Kind.CLOSE or (heard.kind is Kind.GOODBYE and self.asked):
            self._leave()
        elif self.state is State.CONFIRMING:
            self._confirm(heard.kind, speech)
        elif not self.asked:
            self._cut_in(heard.rest if heard.kind is Kind.WAKE else speech.text, heard.kind)

    def _echo(self, text: str, shortest: int = 1) -> bool:
        """Claude's own last words, from a speaker or a loud headset."""
        heard = re.findall(r"\w+", text.lower())
        said = set(re.findall(r"\w+", " ".join(self.said).lower()))
        if len(heard) < shortest or sum(word in said for word in heard) < 0.6 * len(heard):
            return False
        self.echoes = True
        return True

    def _cut_in(self, text: str, kind: Kind):
        """The user spoke while Claude was talking: do they want the word?"""
        self._cancel("cut")
        nod = kind is Kind.YES or _nod(text)
        # A word or two from the sentence may well be the user's.
        if kind is not Kind.WAKE and (nod or self._echo(text, shortest=3)):
            return self._go_on()
        heard = self.said[-1] if self.said else ""
        self._drop()
        self._cancel("still")
        if not self.turn_done:
            self.out.append(Interrupt())
        self.turn_done = True
        self.state = State.LISTENING
        self._question(text)
        self.cut = heard

    def _remark(self, heard, speech: Speech):
        """A piece of something said while Claude works. The work goes on."""
        self.hearing = False
        kind, text = heard.kind, speech.text.strip()
        if kind is Kind.WAKE:
            self.named, text = True, heard.rest
            kind = parse(text).kind
        if kind is Kind.STOP:
            return self._stop()
        if kind is Kind.CLOSE and not (self.question and _only_the_order(text)):
            return self._leave()
        if kind is Kind.GOODBYE:
            # Thanks for an order, perhaps: what it is doing gets done.
            self.bye = not self.question
        elif kind is not Kind.CLOSE and not (speech.overlap and self._echo(text, shortest=3)):
            # A hum may belong to a remark, but does not begin one.
            if self.question or not _nod(text):
                self.question.append(text)
        if self.question:
            self._start("question", QUESTION_SECONDS)
        else:
            self._cancel("question")
            self.named = False
            self._next()

    def _remarked(self):
        """The silence after a remark, or after something that was none."""
        text, sure = " ".join(self.question), self.named
        self.question = []
        self.hearing = self.named = False
        if text and (sure or _means_something(text)):
            self.bye = False
            self.out.append(Play("thinking"))
            if self.turn_done or self.silent:
                # Too late for this answer, or it would be answered in writing.
                self.pending.append((text, False))
            else:
                self.out.append(Remark(text))
        self._next()

    def _go_on(self):
        """It was nothing: say the silenced sentence again."""
        if self.held:
            self.queue.appendleft(self.held)
            self.held = None
            self._next()

    def _question(self, text: str):
        """A piece of a question; the silence after it decides whether more comes."""
        kind = parse(text).kind
        if kind is Kind.CLOSE:
            if not (self.question and _only_the_order(text)):
                return self._leave()
            text = ""
        elif kind is Kind.GOODBYE:
            # After an order it is only polite.
            self.bye = not self.question
            text = ""
        elif kind is Kind.STOP:
            self.question = []
            self.bye = False
            text = ""
        elif kind is Kind.RESUME and not self.question:
            self.out.append(Close())
            return self._open(resume=True)
        if text:
            self.question.append(text)
            self.bye = False
        if self.question or self.bye:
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
            text = " ".join(self.question)
            if self.cut:
                text = f"{CUT_IN}{self.cut}]\n{text}"
            self.out.append(Send(text))
            self.question = []
            self.cut = ""
            self.turn_done = False
            self._think()
        elif name == "question" and self.state is State.LISTENING and self.bye:
            self._leave()
        elif name == "question" and self.state is State.THINKING:
            self._remarked()
        elif name == "idle" and self.state is State.LISTENING:
            self._close()
        elif name == "confirm" and self.state is State.CONFIRMING:
            self._answer(False)
        elif name == "cut" and self.held:
            # The speech never ended, so it was none.
            self._go_on()
        elif name == "cut" and self.talking and not self.asked:
            self.held = Sentence(self.said[-1])
            self.talking = False
            self.out.append(Hush())
            self._start("cut", SPEECH_SECONDS)
        elif name == "still" and self.state is State.THINKING and not self.silent:
            if not self.hearing and not self.question:
                self.out.append(Play("thinking"))
            self._think()

    # --- talking

    def _queue(self, item):
        self.queue.append(item)
        self._next()

    def _next(self):
        """Say what is next, unless something is being said or asked."""
        if self.talking or self.asked or self.held:
            return
        if self.state is State.THINKING and not self.silent and (self.hearing or self.question):
            # Not over the user's remark.
            return
        if self.queue:
            item = self.queue.popleft()
            if isinstance(item, Ask):
                self.asked = item
            if self.silent:
                self.out.append(Write(item.text))
                if self.asked:
                    self.state = State.CONFIRMING
                    return self._start("confirm", TYPED_CONFIRM_SECONDS)
                return self._next()
            self._cancel("still", "idle", "question")
            self.state = State.SPEAKING
            self.talking = True
            self.question = []
            self.said = [*self.said[-1:], item.text]
            self.out.append(Say(item.text))
        elif self.turn_done and self.state is not State.LISTENING:
            if self.pending:
                self._send_pending()
            elif self.silent:
                self._settle()
            else:
                self._listen()
        elif self.state is State.SPEAKING:
            self._think()

    def _spoken(self):
        if not self.talking:
            return
        self.talking = False
        if self.leaving:
            self._close()
        elif self.asked:
            self.state = State.CONFIRMING
            self.out.append(Play("listening"))
            self._start("confirm", CONFIRM_SECONDS)
        else:
            self._next()

    def _answer(self, allowed: bool):
        self._cancel("confirm")
        self.out.append(Answer(self.asked.id, allowed))
        if not self.silent:
            self.out.append(Play("thinking"))
        self.asked = None
        self._think()
        self._next()

    # --- moving between states

    def _open(self, resume: bool):
        self.out += [Open(resume), Play("listening")]
        self.turn_done = True
        self.question = []
        self.said = []
        self.echoes = False
        self.state = State.LISTENING
        self._start("idle", IDLE_SECONDS)

    def _listen(self, sound: bool = True):
        if self.bye:
            return self._leave()
        self._cancel("still")
        self.hearing = self.named = False
        self.state = State.LISTENING
        if sound:
            self.out.append(Play("listening"))
        self._start("idle", IDLE_SECONDS)

    def _think(self):
        self.state = State.THINKING
        if not self.silent:
            self._start("still", STILL_SECONDS)

    def _drop(self):
        """Forget everything unsaid; whatever still waits for a yes gets a no."""
        waiting = [self.asked] if self.asked else []
        waiting += [item for item in self.queue if isinstance(item, Ask)]
        self.out += [Answer(ask.id, False) for ask in waiting]
        self.asked = self.held = None
        self.silent = self.called = self.bye = self.leaving = self.hearing = self.named = False
        self.cut = ""
        self.queue.clear()
        self.question = []
        if self.talking:
            self.talking = False
            self.out.append(Hush())

    def _stop(self):
        self._drop()
        self._cancel("confirm", "cut", "question")
        if not self.turn_done:
            self.out.append(Interrupt())
        self.turn_done = True
        self._listen()

    def _leave(self):
        """The user ended it: a short goodbye, and then it waits to be woken."""
        self._drop()
        self._cancel(*TIMERS)
        # What was typed still gets its answer.
        self.pending = deque(item for item in self.pending if item[1])
        self.turn_done = True
        self.leaving = self.talking = True
        self.state = State.SPEAKING
        self.out += [Close(), Say(BYE)]

    def _close(self):
        leaving = self.leaving
        self._drop()
        if self.state not in (State.WAITING, State.OFF):
            self._cancel(*TIMERS)
            self.out += [Play("off")] if leaving else [Play("off"), Close()]
        self.turn_done = True
        self.state = State.WAITING

    def _start(self, name: str, seconds: float):
        self.out.append(StartTimer(name, seconds))

    def _cancel(self, *names: str):
        self.out += [CancelTimer(name) for name in names]
