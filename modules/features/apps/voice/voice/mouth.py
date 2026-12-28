"""Turns a sentence into sound, with a Piper voice."""

from pathlib import Path

import numpy as np
from piper import PiperVoice


class Mouth:
    def __init__(self, models: Path):
        self.voice = PiperVoice.load(models / "voice.onnx")
        self.rate = self.voice.config.sample_rate

    def synthesize(self, text: str) -> np.ndarray:
        chunks = [chunk.audio_int16_array for chunk in self.voice.synthesize(text)]
        return np.concatenate(chunks) if chunks else np.zeros(0, dtype=np.int16)
