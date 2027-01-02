"""Real models: runs only where VOICE_MODELS points at them."""

import os
import unittest
from pathlib import Path

import numpy as np

from voice.audio import FRAME, RATE
from voice.conversation import Conversation, Remark, Sentence, Speech, State, Timeout
from voice.phrases import Kind, parse

MODELS = os.environ.get("VOICE_MODELS")


@unittest.skipUnless(MODELS, "needs the models")
class Hearing(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        global SynthesisConfig
        from piper import SynthesisConfig

        from voice.ears import Ears
        from voice.mouth import Mouth

        cls.ears, cls.mouth = Ears(Path(MODELS)), Mouth(Path(MODELS))

    def hear(self, *samples):
        """Everything in one row, as the microphone would bring it."""
        sound = np.concatenate([np.zeros(RATE), *samples, np.zeros(RATE)]).astype(np.float32)
        starts, texts = 0, []
        for i in range(0, len(sound) - FRAME, FRAME):
            started, pieces = self.ears.feed(sound[i : i + FRAME])
            starts += started
            texts += [self.ears.transcribe(piece.samples) for piece in pieces]
        self.assertGreaterEqual(len(texts), starts)
        return texts

    def say(self, text):
        # Piper varies every reading a little; a test has to hear the same one.
        steady = SynthesisConfig(noise_scale=0, noise_w_scale=0)
        made = np.concatenate(
            [c.audio_float_array for c in self.mouth.voice.synthesize(text, steady)]
        )
        at = np.arange(0, len(made) - 1, self.mouth.rate / RATE)
        return np.interp(at, np.arange(len(made)), made)

    def test_wake_with_a_question(self):
        # Any one of these can come out as "Okej, Klot": the models round differently
        # on another processor, and that is enough.
        names = ("Klod,", "Kloud,", "Klaud,", "Klot,", "Klod.")
        heard = [parse(" ".join(self.hear(self.say(f"Hej {name} co mam dziś na liście?")))) for name in names]
        woken = [h.rest for h in heard if h.kind is Kind.WAKE]
        self.assertGreaterEqual(len(woken), 2, heard)
        for rest in woken:
            self.assertIn("na liście", rest)

    def test_commands(self):
        for text, kind in (("Dzięki, to wszystko.", Kind.CLOSE), ("Dzięki Kloud.", Kind.GOODBYE), ("Do widzenia.", Kind.GOODBYE), ("Stop!", Kind.STOP), ("Wróć do poprzedniej.", Kind.RESUME)):
            with self.subTest(text):
                self.assertIs(parse(" ".join(self.hear(self.say(text)))).kind, kind)

    def test_a_click_is_no_speech_and_leaves_nothing_open(self):
        click = np.zeros(RATE // 5)
        click[:40] = 0.9
        self.assertEqual("".join(self.hear(click)), "")
        self.assertFalse(self.ears.speaking)

    def test_noise_does_not_reach_claude_while_it_works(self):
        rng = np.random.default_rng(3)
        bang, keys = np.zeros(RATE), np.zeros(RATE * 2)
        bang[2000:6000] = rng.normal(0, 0.6, 4000) * np.exp(-np.arange(4000) / 700)
        for i in range(0, len(keys) - 400, 2600):
            keys[i : i + 400] = rng.normal(0, 0.25, 400) * np.exp(-np.arange(400) / 60)
        fan = np.convolve(rng.normal(0, 0.3, RATE * 2), np.ones(24) / 24, "same")
        for name, noise in (("bang", bang), ("keys", keys), ("fan", fan)):
            with self.subTest(name):
                talk = Conversation(state=State.THINKING, turn_done=False)
                done = [a for text in self.hear(noise) for a in talk.handle(Speech(text))]
                done += talk.handle(Timeout("question"))
                self.assertFalse([a for a in done if isinstance(a, Remark)])
                self.assertIs(talk.state, State.THINKING)
                talk.handle(Sentence("Gotowe."))
                self.assertIs(talk.state, State.SPEAKING)
