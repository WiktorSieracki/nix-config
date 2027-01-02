#!/data/data/com.termux/files/usr/bin/python3
"""The ears and the mouth of the voice assistant on an old phone, in Termux.

`run` watches whether the desktop is on. Only when it is off does `listen` run, a
process of its own, so that without it there is no microphone and no model in memory.
Speech becomes text here. What is said before "hej Claude" never leaves the phone.
Nothing but Python's own library: the phone has no numpy.
"""

import contextlib
import ctypes
import fcntl
import ipaddress
import json
import os
import queue
import signal
import socket
import subprocess
import sys
import threading
import time
import uuid
from array import array
from collections import deque
from pathlib import Path

import tuning
from phrases import Kind, parse

HERE = Path(__file__).resolve().parent
DESKTOP = os.environ.get("VOICE_DESKTOP", "desktopnixos")
SERVER = os.environ.get("VOICE_SERVER", "vps-nixos")
PORT = int(os.environ.get("VOICE_PORT", "8765"))
STATE = Path(os.environ.get("VOICE_STATE", HERE / "state"))

RATE = 16000
FRAME = 512
THREADS = 2
# The wake phrase opens a piece of speech, so of a long one (the television) this much
# is enough to know.
WAKE_SECONDS = 2.5
ROUND_SECONDS = 10
# The desktop is off after this many rounds without an answer, and on after a single one.
MISSES = 3
LONGEST_WAIT = 300
# Without the desktop there is no charger either. Below this the phone keeps its battery
# for what nothing else can do: turning the desktop on.
BATTERY_LOW, BATTERY_ENOUGH = 30, 40
ALIVE_SECONDS, GONE_SECONDS = 15, 45
# A microphone that Android withholds gives zeros; a real one has noise.
SILENCE, SILENCE_SECONDS = 4, 60
TAILNET = ipaddress.ip_network("100.64.0.0/10")

# It holds the microphone, so it must not outlive the one who listens.
PULSE = (
    "pulseaudio -n --daemonize=no --exit-idle-time=10 --use-pid-file=no"
    " -L module-native-protocol-unix -L module-sles-source -L module-sles-sink"
).split()
# Or its tools start another one by themselves, which stays.
os.environ["PULSE_CLIENTCONFIG"] = str(HERE / "client.conf")
RECORD = f"parec --raw --format=s16le --rate={RATE} --channels=1 --latency-msec=60".split()
PLAY = "pacat --raw --format=s16le --channels=1 --latency-msec=100 --rate={}"


def say(text: str):
    print(time.strftime("%m-%d %H:%M:%S"), text, flush=True)


# --- may it listen?


class Watch:
    """Listens only when the desktop is surely off and the battery can bear it."""

    def __init__(self):
        self.missed = 0
        self.saving = False

    def step(self, desktop: bool, battery: int, charging: bool) -> str:
        self.missed = 0 if desktop else self.missed + 1
        self.saving = not charging and battery < (BATTERY_ENOUGH if self.saving else BATTERY_LOW)
        if desktop:
            return "the desktop is on"
        if self.missed < MISSES:
            return "the desktop may be off"
        return "the battery is low" if self.saving else "listening"


def desktop_answers() -> bool:
    ping = ["ping", "-c1", "-W2", DESKTOP]
    return subprocess.run(ping, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


def battery() -> tuple[int, bool]:
    """Percent, and whether a cable feeds the phone. Unreadable counts as empty."""
    at = Path(os.environ.get("VOICE_BATTERY", "/sys/class/power_supply/battery"))
    try:
        # "Not charging" and "Full" are said of a phone on its cable.
        return int((at / "capacity").read_text()), (at / "status").read_text().strip() != "Discharging"
    except (OSError, ValueError):
        return 0, False


class Retry:
    """When to start the listener again. A server that is down must not cost the battery."""

    def __init__(self):
        self.wait = self.next = 0
        self.began = 0.0

    def due(self, now: float) -> bool:
        """Call it while the listener is not running; yes means: start it now."""
        if self.began and now - self.began > LONGEST_WAIT:
            self.wait = 0  # It did run.
        if self.began:
            self.next, self.began = now + self.wait, 0.0
            self.wait = min(LONGEST_WAIT, max(ROUND_SECONDS, self.wait * 2))
        if now < self.next:
            return False
        self.began = now
        return True


def stop(process):
    """With all it started: the microphone must be let go for certain."""
    if not process:
        return
    for how, wait in ((signal.SIGTERM, 3), (signal.SIGKILL, 5)):
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.killpg(process.pid, how)
        with contextlib.suppress(subprocess.TimeoutExpired):
            process.wait(wait)


def run():
    lock = open(HERE / "lock", "a+")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        sys.exit("already running")
    lock.truncate(0)
    lock.write(str(os.getpid()))
    lock.flush()
    signal.signal(signal.SIGTERM, lambda *_: sys.exit())
    let_go()
    watch, retry, listener, period, before = Watch(), Retry(), None, None, None
    try:
        while True:
            verdict = watch.step(desktop_answers(), *battery())
            if verdict != before:
                say(verdict)
                STATE.write_text(verdict + "\n")
                before = verdict
            if verdict == "the desktop is on":
                period = None
            if verdict == "listening":
                if (not listener or listener.poll() is not None) and retry.due(time.monotonic()):
                    # If Android killed only the listener, the rest still has the microphone.
                    stop(listener)
                    # One conversation, also when the line breaks in between.
                    period = period or str(uuid.uuid4())
                    listener = subprocess.Popen([sys.executable, __file__, "listen", period], start_new_session=True)
            else:
                stop(listener)
                listener, retry = None, Retry()
            time.sleep(ROUND_SECONDS)
    finally:
        stop(listener)


# --- ears


class Ears:
    """The same detector and recognizer as voice/ears.py, through the C library."""

    def __init__(self, home: Path = HERE):
        layout = json.loads((home / "layout.json").read_text())
        models = home / "models"
        lib = home / "lib"
        if (lib / "libonnxruntime.so").exists():
            ctypes.CDLL(str(lib / "libonnxruntime.so"), mode=ctypes.RTLD_GLOBAL)
        self.c = ctypes.CDLL(str(lib / "libsherpa-onnx-c-api.so"))
        self.text_at = layout["text"]
        for name, result, *args in (
            ("CreateOfflineRecognizer", "p", "p"), ("CreateOfflineStream", "p", "p"),
            ("DestroyOfflineStream", None, "p"), ("DecodeOfflineStream", None, "p", "p"),
            ("AcceptWaveformOffline", None, "p", "i", "p", "i"), ("GetOfflineStreamResult", "p", "p"),
            ("DestroyOfflineRecognizerResult", None, "p"), ("CreateVoiceActivityDetector", "p", "p", "f"),
            ("VoiceActivityDetectorAcceptWaveform", None, "p", "p", "i"), ("VoiceActivityDetectorEmpty", "i", "p"),
            ("VoiceActivityDetectorDetected", "i", "p"), ("VoiceActivityDetectorFront", "p", "p"),
            ("VoiceActivityDetectorPop", None, "p"), ("DestroySpeechSegment", None, "p"),
        ):  # fmt: skip
            types = {"p": ctypes.c_void_p, "i": ctypes.c_int32, "f": ctypes.c_float, None: None}
            function = getattr(self.c, f"SherpaOnnx{name}")
            function.restype, function.argtypes = types[result], [types[a] for a in args]

        parakeet = models / "parakeet"
        self.recognizer = self.c.SherpaOnnxCreateOfflineRecognizer(self.struct(layout, "asr", {
            "feat_config.sample_rate": RATE, "feat_config.feature_dim": 80,
            "model_config.transducer.encoder": str(parakeet / "encoder.int8.onnx"),
            "model_config.transducer.decoder": str(parakeet / "decoder.int8.onnx"),
            "model_config.transducer.joiner": str(parakeet / "joiner.int8.onnx"),
            "model_config.tokens": str(parakeet / "tokens.txt"),
            "model_config.num_threads": THREADS, "model_config.provider": "cpu",
            "model_config.model_type": "nemo_transducer", "decoding_method": "greedy_search",
        }))  # fmt: skip
        self.vad = self.c.SherpaOnnxCreateVoiceActivityDetector(self.struct(layout, "vad", {
            "silero_vad.model": str(models / "silero_vad.onnx"),
            "silero_vad.threshold": float(tuning.SENSITIVITY),
            "silero_vad.min_silence_duration": float(tuning.PAUSE_SECONDS),
            "silero_vad.min_speech_duration": float(tuning.SHORTEST_SECONDS),
            "silero_vad.max_speech_duration": float(tuning.LONGEST_SECONDS),
            "silero_vad.window_size": FRAME, "sample_rate": RATE, "num_threads": 1, "provider": "cpu",
        }), 60.0)  # fmt: skip
        if not self.recognizer or not self.vad:
            raise RuntimeError("the models could not be loaded")
        self.recent = deque(maxlen=(tuning.LONGEST_SECONDS + 5) * RATE // FRAME)
        self.heard = 0
        self.speaking = False

    def struct(self, layout: dict, kind: str, values: dict):
        """A config of the library, all zeros but for these fields."""
        made = ctypes.create_string_buffer(layout[kind])
        # The library copies the strings while it reads the config.
        made.kept = []
        for name, value in values.items():
            if isinstance(value, str):
                made.kept.append(ctypes.c_char_p(value.encode()))
                field = made.kept[-1]
            else:
                field = ctypes.c_float(value) if isinstance(value, float) else ctypes.c_int32(value)
            ctypes.memmove(ctypes.addressof(made) + layout[f"{kind}.{name}"], ctypes.byref(field), ctypes.sizeof(field))
        return made

    def feed(self, frame: array) -> tuple[bool, list[tuple[array, float]]]:
        """Did speech just begin, and which pieces of it have ended, and how long ago did each begin?"""
        floats = (ctypes.c_float * len(frame))(*[x / 32768 for x in frame])
        self.c.SherpaOnnxVoiceActivityDetectorAcceptWaveform(self.vad, floats, len(frame))
        self.recent.append(frame)
        self.heard += len(frame)
        was, self.speaking = self.speaking, bool(self.c.SherpaOnnxVoiceActivityDetectorDetected(self.vad))
        pieces = []
        while not self.c.SherpaOnnxVoiceActivityDetectorEmpty(self.vad):
            front = self.c.SherpaOnnxVoiceActivityDetectorFront(self.vad)
            start = ctypes.c_int64.from_address(front).value
            length = ctypes.c_int32.from_address(front + 16).value
            self.c.SherpaOnnxDestroySpeechSegment(front)
            self.c.SherpaOnnxVoiceActivityDetectorPop(self.vad)
            pieces.append((self.cut(self.heard - start, length), (self.heard - start) / RATE))
        if was and not self.speaking and not pieces:
            pieces.append((array("h"), 0.0))
        return self.speaking and not was, pieces

    def cut(self, age: int, length: int) -> array:
        sound = array("h")
        for frame in self.recent:
            sound.extend(frame)
        start = max(0, len(sound) - age - int(tuning.LEAD_SECONDS * RATE))
        return sound[start : len(sound) - age + length]

    def transcribe(self, samples: array) -> str:
        if not samples:
            return ""
        half = RATE // 2
        sound = (ctypes.c_float * (len(samples) + 2 * half))()
        sound[half : half + len(samples)] = [x / 32768 for x in samples]
        stream = self.c.SherpaOnnxCreateOfflineStream(self.recognizer)
        self.c.SherpaOnnxAcceptWaveformOffline(stream, RATE, sound, len(sound))
        self.c.SherpaOnnxDecodeOfflineStream(self.recognizer, stream)
        result = self.c.SherpaOnnxGetOfflineStreamResult(stream)
        text = ctypes.c_char_p.from_address(result + self.text_at).value or b""
        self.c.SherpaOnnxDestroyOfflineRecognizerResult(result)
        self.c.SherpaOnnxDestroyOfflineStream(stream)
        return text.decode(errors="replace").strip()


class Gate:
    """What may leave the phone: nothing, until somebody says "hej Claude"."""

    def __init__(self, transcribe):
        self.transcribe = transcribe
        self.open = False

    def state(self, word: str):
        self.open = word not in ("waiting", "off")

    def text(self, samples: array) -> str | None:
        if self.open:
            return self.transcribe(samples)
        most = int(WAKE_SECONDS * RATE)
        text = self.transcribe(samples[:most])
        if parse(text).kind is not Kind.WAKE:
            return None
        if len(samples) > most:
            whole = self.transcribe(samples)
            # With more words around it, the phrase may come out differently.
            text = whole if parse(whole).kind is Kind.WAKE else text
        self.open = True
        return text


# --- the line


def in_tailnet(address: str) -> bool:
    return ipaddress.ip_address(address) in TAILNET


class Line:
    def __init__(self, server: str = SERVER, port: int = PORT):
        address = socket.gethostbyname(server)
        if not in_tailnet(address):
            # Without Tailscale the name may lead anywhere.
            raise OSError(f"{server} is not in the tailnet")
        self.socket = socket.create_connection((address, port), timeout=10)
        self.socket.settimeout(GONE_SECONDS)
        self.socket.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.file = self.socket.makefile("rb")
        self.lock = threading.Lock()

    def send(self, **news):
        with self.lock:
            self.socket.sendall(json.dumps(news, ensure_ascii=False).encode() + b"\n")

    def receive(self) -> tuple[dict, bytes]:
        line = self.file.readline()
        if not line:
            raise OSError("the server hung up")
        news = json.loads(line)
        size = int(news.get("bytes", 0))
        sound = self.file.read(size)
        if len(sound) < size:
            raise OSError("the server hung up")
        return news, sound


class Player:
    def __init__(self, line: Line):
        self.line = line
        self.sounds = queue.Queue()
        self.process = None
        self.lock = threading.Lock()
        self.hushed = self.last = 0

    def work(self):
        while True:
            number, rate, sound = self.sounds.get()
            with self.lock:
                silent = number <= self.hushed
                if not silent:
                    self.process = subprocess.Popen(PLAY.format(rate).split(), stdin=subprocess.PIPE)
            if not silent:
                with contextlib.suppress(OSError):
                    self.process.communicate(sound)
            self.line.send(played=number)

    def play(self, number: int, rate: int, sound: bytes):
        self.last = number
        self.sounds.put((number, rate, sound))

    def hush(self):
        with self.lock:
            self.hushed = self.last
            if self.process and self.process.poll() is None:
                self.process.kill()


class Listener:
    def __init__(self, line: Line, ears: Ears):
        self.line, self.ears = line, ears
        self.gate = Gate(ears.transcribe)
        self.player = Player(line)
        self.pieces = queue.Queue()
        self.on = threading.Event()
        self.on.set()

    def obey(self):
        """What the server says."""
        while True:
            news, sound = self.line.receive()
            if "state" in news:
                self.gate.state(news["state"])
                (self.on.clear if news["state"] == "off" else self.on.set)()
            elif "play" in news:
                self.player.play(int(news["play"]), int(news["rate"]), sound)
            elif "hush" in news:
                self.player.hush()

    def alive(self):
        parent = os.getppid()
        while os.getppid() == parent:
            self.line.send(alive=True)
            time.sleep(ALIVE_SECONDS)

    def understand(self):
        """In order, so that a new start never overtakes the text before it."""
        while True:
            samples, began = self.pieces.get()
            if samples is None:
                if self.gate.open:
                    self.line.send(started=True)
            elif (text := self.gate.text(samples)) is not None:
                self.line.send(speech=text, age=round(time.monotonic() - began, 3))

    def hear(self):
        loudest, frames = 0, 0
        while True:
            self.on.wait()
            microphone = subprocess.Popen(RECORD, stdout=subprocess.PIPE)
            try:
                while self.on.is_set():
                    data = microphone.stdout.read(FRAME * 2)
                    if len(data) < FRAME * 2:
                        raise OSError("no sound from the microphone")
                    frame = array("h", data)
                    started, ended = self.ears.feed(frame)
                    for samples, age in ended:
                        self.pieces.put((samples, time.monotonic() - age))
                    if started:
                        self.pieces.put((None, 0))
                    loudest, frames = max(loudest, max(frame), -min(frame)), frames + 1
                    if frames * FRAME >= SILENCE_SECONDS * RATE:
                        if loudest <= SILENCE:
                            say("Android gives no sound: opening the window of Termux")
                            open_window()
                        loudest, frames = 0, 0
            finally:
                microphone.kill()
                microphone.wait()

    def run(self):
        """Until any part of it fails. Then `run` starts all of it again."""
        broken = queue.Queue()

        def part(work):
            try:
                work()
                broken.put("the watcher is gone")
            except Exception as error:
                broken.put(f"{type(error).__name__}: {error}")

        for work in (self.obey, self.alive, self.understand, self.player.work, self.hear):
            threading.Thread(target=part, args=(work,), daemon=True).start()
        return broken.get()


def open_window():
    """Android promises the microphone only to an app whose window was open."""
    with contextlib.suppress(OSError):
        subprocess.run(["am", "start", "-n", "com.termux/.app.TermuxActivity"], stdout=subprocess.DEVNULL)


def let_go():
    """Of the microphone, should an earlier listener have died without doing that."""
    with contextlib.suppress(OSError):
        subprocess.run(["pkill", "-x", "pulseaudio"])


def start_pulse():
    let_go()
    pulse = subprocess.Popen(PULSE)
    for _ in range(50):
        if subprocess.run(["pactl", "info"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
            return pulse
        time.sleep(0.1)
    raise OSError("PulseAudio did not start")


def listen(period: str):
    signal.signal(signal.SIGTERM, lambda *_: sys.exit())
    try:
        # The server first: without it nobody would answer, so nobody listens.
        line = Line()
        line.send(hello=period)
        first, _ = line.receive()
        ears = Ears()
        start_pulse()
        listener = Listener(line, ears)
        listener.gate.state(first["state"])
        if first["state"] == "off":
            listener.on.clear()
        say("connected, the microphone is on")
        say(f"stopped: {listener.run()}")
    except (OSError, RuntimeError, ValueError, KeyError) as error:
        say(f"not listening: {error}")
    finally:
        if os.getpgid(0) == os.getpid():
            # PulseAudio and the rest. There is nothing to save.
            os.killpg(0, signal.SIGKILL)


def check():
    """For setting it up: does the phone hear, play and reach both machines?"""
    fine = True

    def tell(good, text):
        nonlocal fine
        fine = fine and good
        print("ok     " if good else "PROBLEM", text)

    level, charging = battery()
    tell(level > 0, f"battery {level} %, {'on a cable' if charging else 'no cable'}")
    print("       ", "the desktop is", "on" if desktop_answers() else "off or not reachable")
    try:
        tell(in_tailnet(socket.gethostbyname(SERVER)), f"{SERVER} is reached through Tailscale")
    except OSError:
        tell(False, f"{SERVER} is not found: is Tailscale on?")
    pulse = None
    open_window()
    time.sleep(3)
    try:
        pulse = start_pulse()
        print("        speak now, for 3 seconds")
        sound = subprocess.Popen(RECORD, stdout=subprocess.PIPE)
        frames = array("h", sound.stdout.read(3 * RATE * 2))
        sound.kill()
        loudest = max(map(abs, frames), default=0)
        tell(loudest > SILENCE, f"microphone, loudest sample {loudest} of 32767")
        began = time.monotonic()
        text = Ears().transcribe(frames)
        print(f"        understood in {time.monotonic() - began:.1f} s with loading: {text!r}")
        print("        and this is what it recorded")
        subprocess.run(PLAY.format(RATE).split(), input=frames.tobytes())
    except (OSError, RuntimeError) as error:
        tell(False, str(error))
    finally:
        if pulse:
            pulse.kill()
    sys.exit(not fine)


if __name__ == "__main__":
    match sys.argv[1:]:
        case ["run"]:
            run()
        case ["listen", period]:
            listen(period)
        case ["check"]:
            check()
        case ["status"]:
            print(STATE.read_text().strip() if STATE.exists() else "not running")
        case _:
            sys.exit("Usage: voice_phone.py run|check|status")
