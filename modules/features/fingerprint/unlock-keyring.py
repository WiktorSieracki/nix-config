"""Unlock the running login keyring with the password on stdin.

`gnome-keyring-daemon --unlock` only starts a new daemon, so this speaks the
control protocol pam_gnome_keyring uses (daemon/control in its source): one
credentials byte, then <packet length> <operation> <string length> <string>.
"""

import os
import socket
import struct
import sys

UNLOCK = 1
RESULTS = {0: "ok", 1: "wrong password", 2: "failed", 3: "no daemon"}

password = sys.stdin.buffer.read()
with socket.socket(socket.AF_UNIX) as control:
    control.settimeout(10)
    control.connect(os.path.join(os.environ["XDG_RUNTIME_DIR"], "keyring/control"))
    control.sendall(
        b"\0" + struct.pack(">III", 12 + len(password), UNLOCK, len(password)) + password
    )
    _, result = struct.unpack(">II", control.recv(8, socket.MSG_WAITALL))
if result != 0:
    sys.exit(f"keyring not unlocked: {RESULTS.get(result, result)}")
