"""A mouse of its own, through zwlr_virtual_pointer_v1.

It speaks the Wayland wire format itself: the few messages needed are less than
bindings would be. Positions are a share of the whole desktop, all monitors
together. Binding the pointer to one monitor looks simpler, but then the position
turns with a rotated panel.
"""

import socket
import struct
import time
from pathlib import Path

BUTTONS = {"left": 0x110, "right": 0x111, "middle": 0x112}
MANAGER = "zwlr_virtual_pointer_manager_v1"
# One notch of a wheel, as compositors report it.
NOTCH = 15
# Programs need to see the pointer arrive before the press, and a press that lasts.
PAUSE = 0.06
WHOLE = 1 << 24


def _text(value: str) -> bytes:
    data = value.encode() + b"\0"
    return struct.pack("=I", len(data)) + data + b"\0" * (-len(data) % 4)


class Pointer:
    def __init__(self, path: Path):
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.settimeout(5)
        self.buffer = b""
        self.last = 1  # wl_display
        try:
            self.socket.connect(str(path))
            self.pointer = self._bind()
        except BaseException:
            self.socket.close()
            raise

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.socket.close()

    # --- the wire

    def _new(self) -> int:
        self.last += 1
        return self.last

    def _send(self, target: int, opcode: int, payload: bytes = b""):
        self.socket.sendall(struct.pack("=IHH", target, opcode, 8 + len(payload)) + payload)

    def _events(self):
        """Everything up to the answer to a sync; by then all was dealt with."""
        done = self._new()
        self._send(1, 0, struct.pack("=I", done))
        while True:
            while len(self.buffer) < 8 or len(self.buffer) < struct.unpack_from("=H", self.buffer, 6)[0]:
                data = self.socket.recv(65536)
                if not data:
                    raise OSError("the compositor closed the connection")
                self.buffer += data
            target, opcode, size = struct.unpack_from("=IHH", self.buffer)
            payload, self.buffer = self.buffer[8:size], self.buffer[size:]
            if target == 1 and opcode == 0:
                raise OSError(f"the compositor refused: {self._string(payload, 8)}")
            if target == done:
                return
            yield target, opcode, payload

    @staticmethod
    def _string(payload: bytes, at: int) -> str:
        length = struct.unpack_from("=I", payload, at)[0]
        return payload[at + 4 : at + 3 + length].decode(errors="replace")

    def _bind(self) -> int:
        registry = self._new()
        self._send(1, 1, struct.pack("=I", registry))
        found = {}
        for target, opcode, payload in self._events():
            if target == registry and opcode == 0:
                name = struct.unpack_from("=I", payload)[0]
                found[self._string(payload, 4)] = name
        if MANAGER not in found:
            raise OSError("this desktop lets no program move the pointer")
        manager, pointer = self._new(), self._new()
        self._send(registry, 0, struct.pack("=I", found[MANAGER]) + _text(MANAGER) + struct.pack("=II", 1, manager))
        # No seat: the compositor takes its own.
        self._send(manager, 0, struct.pack("=II", 0, pointer))
        self._sync()
        return pointer

    def _sync(self):
        for _ in self._events():
            pass

    def _do(self, opcode: int, layout: str, *values):
        now = time.monotonic_ns() // 1_000_000 & 0xFFFFFFFF
        self._send(self.pointer, opcode, struct.pack("=I" + layout, now, *values))

    def _frame(self):
        self._send(self.pointer, 4)
        self._sync()

    # --- the hand

    def move(self, x: float, y: float):
        """To a share, 0 to 1, of the desktop's width and height."""
        self._do(1, "IIII", round(x * WHOLE), round(y * WHOLE), WHOLE, WHOLE)
        self._frame()
        time.sleep(PAUSE)

    def press(self, button: str, down: bool):
        self._do(2, "II", BUTTONS[button], int(down))
        self._frame()
        time.sleep(PAUSE)

    def click(self, button: str = "left", times: int = 1):
        for _ in range(times):
            self.press(button, True)
            self.press(button, False)

    def drag(self, start: tuple[float, float], end: tuple[float, float], steps: int = 12):
        self.move(*start)
        self.press("left", True)
        try:
            for step in range(1, steps + 1):
                self.move(*(a + (b - a) * step / steps for a, b in zip(start, end, strict=True)))
        finally:
            self.press("left", False)

    def scroll(self, direction: str, notches: int):
        axis = 0 if direction in ("up", "down") else 1
        sign = -1 if direction in ("up", "left") else 1
        for _ in range(notches):
            self._send(self.pointer, 5, struct.pack("=I", 0))  # a wheel
            self._do(7, "Iii", axis, sign * NOTCH * 256, sign)
            self._frame()
            time.sleep(PAUSE / 3)
