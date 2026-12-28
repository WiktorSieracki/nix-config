"""The microphone, the speaker and the signal sounds, through PipeWire's own tools.

They follow the default devices, so a headset that comes and goes needs no code.
"""

import asyncio
import contextlib
import logging
import os
import shlex

import numpy as np

RATE = 16000
FRAME = 512  # what the voice detector takes at once: 32 ms

# The tests put a recording and a file here.
RECORD = os.environ.get(
    "VOICE_RECORD", f"pw-record --raw --format s16 --rate {RATE} --channels 1 -"
)
PLAY = os.environ.get("VOICE_PLAY", "pw-play --raw --format s16 --channels 1 --rate {rate} -")

log = logging.getLogger("voice")


async def _stop(process):
    with contextlib.suppress(ProcessLookupError):
        process.kill()
    await process.wait()


class Microphone:
    """Frames of sound for as long as it is on. Off really lets go of the device."""

    def __init__(self, command: str = RECORD, retry: float = 1.0):
        self.command = shlex.split(command)
        self.retry = retry
        self.on = asyncio.Event()
        self.on.set()
        self.process = None

    async def frames(self):
        gone = False
        while True:
            await self.on.wait()
            self.process = await asyncio.create_subprocess_exec(
                *self.command, stdout=asyncio.subprocess.PIPE
            )
            try:
                while self.on.is_set():
                    data = await self.process.stdout.readexactly(FRAME * 2)
                    gone = False
                    yield np.frombuffer(data, dtype=np.int16).astype(np.float32) / 32768
            except asyncio.IncompleteReadError:
                if self.on.is_set() and not gone:
                    # Once, not every second until it is back.
                    log.warning("no sound from the microphone, trying until there is")
                    gone = True
            finally:
                await _stop(self.process)
            await asyncio.sleep(self.retry)

    def switch(self, on: bool):
        if on:
            self.on.set()
        else:
            self.on.clear()
            if self.process and self.process.returncode is None:
                self.process.kill()


class Speaker:
    def __init__(self, command: str = PLAY):
        self.command = command
        self.process = None

    async def play(self, samples: np.ndarray, rate: int):
        """Returns when the sound is over, or when hush() cut it."""
        command = shlex.split(self.command.format(rate=rate))
        process = await asyncio.create_subprocess_exec(*command, stdin=asyncio.subprocess.PIPE)
        self.process = process
        try:
            with contextlib.suppress(BrokenPipeError, ConnectionResetError):
                process.stdin.write(samples.astype(np.int16).tobytes())
                await process.stdin.drain()
                process.stdin.close()
            await process.wait()
        finally:
            await _stop(process)

    def hush(self):
        if self.process and self.process.returncode is None:
            self.process.kill()


SOUND_RATE = 22050


def _tone(*notes: float, seconds: float = 0.09, volume: float = 0.18) -> np.ndarray:
    t = np.arange(int(SOUND_RATE * seconds)) / SOUND_RATE
    fade = np.minimum(1, np.minimum(t, seconds - t) / 0.015)
    tones = [np.sin(2 * np.pi * note * t) * fade for note in notes]
    # Bluetooth and USB headsets swallow the start of a sound.
    lead = np.zeros(int(SOUND_RATE * 0.05))
    return (np.concatenate([lead, *tones]) * volume * 32767).astype(np.int16)


SOUNDS = {
    "listening": _tone(660, 880),
    "thinking": _tone(440, volume=0.1),
    "off": _tone(660, 440),
}
