"""Real models: runs only where VOICE_MODELS points at them."""

import os
import unittest
from pathlib import Path

import numpy as np

from voice.audio import FRAME, RATE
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
