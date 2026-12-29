"""Finds speech in the sound of the microphone and turns it into text, on the CPU."""

from collections import deque
from pathlib import Path
from typing import NamedTuple

import numpy as np
import sherpa_onnx

from .audio import FRAME, RATE

# A pause this long ends a piece of speech. A question may have longer pauses:
# see conversation.QUESTION_SECONDS.
PAUSE_SECONDS = 0.4
# The defaults (0.5 and 0.25 s) lose "stop" and a lone "tak"; see notes.md.
SENSITIVITY = 0.35
SHORTEST_SECONDS = 0.05
THREADS = 4
# The detector cuts off the first consonant: "top" for "stop", "ey" for "hey".
LEAD_SECONDS = 0.25
LONGEST_SECONDS = 25


class Piece(NamedTuple):
    samples: np.ndarray
    # How long ago it began, counted from the newest frame.
    age: float


class Ears:
    def __init__(self, models: Path):
        config = sherpa_onnx.VadModelConfig()
        config.sample_rate = RATE
        config.silero_vad.model = str(models / "silero_vad.onnx")
        config.silero_vad.threshold = SENSITIVITY
        config.silero_vad.min_silence_duration = PAUSE_SECONDS
        config.silero_vad.min_speech_duration = SHORTEST_SECONDS
        config.silero_vad.max_speech_duration = LONGEST_SECONDS
        self.vad = sherpa_onnx.VoiceActivityDetector(config, buffer_size_in_seconds=60)
        parakeet = models / "parakeet"
        self.recognizer = sherpa_onnx.OfflineRecognizer.from_transducer(
            encoder=str(parakeet / "encoder.int8.onnx"),
            decoder=str(parakeet / "decoder.int8.onnx"),
            joiner=str(parakeet / "joiner.int8.onnx"),
            tokens=str(parakeet / "tokens.txt"),
            num_threads=THREADS,
            model_type="nemo_transducer",
        )
        self.recent = deque(maxlen=(LONGEST_SECONDS + 5) * RATE // FRAME)
        self.heard = 0
        self.speaking = False

    def feed(self, frame: np.ndarray) -> tuple[bool, list[Piece]]:
        """Did speech just begin, and which pieces of it have ended?"""
        self.vad.accept_waveform(frame)
        self.recent.append(frame)
        self.heard += FRAME
        was, self.speaking = self.speaking, self.vad.is_speech_detected()
        pieces = []
        while not self.vad.empty():
            front = self.vad.front
            age = self.heard - front.start
            pieces.append(Piece(self.cut(age, len(front.samples)), age / RATE))
            self.vad.pop()
        if was and not self.speaking and not pieces:
            # Too short to be speech, but the conversation was told it began.
            pieces.append(Piece(np.zeros(0, dtype=np.float32), 0.0))
        return self.speaking and not was, pieces

    def cut(self, age: int, length: int) -> np.ndarray:
        """The sound that began `age` samples ago, with a little from before it."""
        sound = np.concatenate(self.recent)
        start = max(0, len(sound) - age - int(LEAD_SECONDS * RATE))
        return sound[start : len(sound) - age + length]

    def reset(self):
        self.vad.reset()
        self.recent.clear()
        self.heard = 0
        self.speaking = False

    def transcribe(self, samples: np.ndarray) -> str:
        if not len(samples):
            return ""
        # Without silence around it, a short phrase is often misheard.
        silence = np.zeros(RATE // 2, dtype=np.float32)
        stream = self.recognizer.create_stream()
        stream.accept_waveform(RATE, np.concatenate([silence, samples, silence]))
        self.recognizer.decode_stream(stream)
        return stream.result.text.strip()
