"""Listen to the fingerprint reader for as long as the login screen is up.

A touch then logs in without a key press, and the password field stays usable
meanwhile (SDDM itself can only do one of the two at a time).

A recognised finger leaves a pass only root can write or read. The greeter sees
the public `state` and logs in with an empty password; PAM takes the pass
(take-pass.sh), once and only within seconds.

Not built on `fprintd-verify`: it drops a result that comes before its start
call returned, and then waits forever.
"""

import os
import re
import signal
import subprocess
import sys
import time
from pathlib import Path

from jeepney import DBusAddress, HeaderFields, MatchRule, message_bus, new_method_call
from jeepney.io.blocking import open_dbus_connection
from jeepney.wrappers import DBusErrorResponse, unwrap_msg

RUN = Path("/run/fingerprint-login")
PASSES = RUN / "pass"
PRINTS = Path("/var/lib/fprint")
FPRINT = "net.reactivated.Fprint"
DEVICE = f"{FPRINT}.Device"


def state(*words):
    """Tell the greeter: "<unique> listening | refused | match <account> | off"."""
    new = RUN / "state.new"
    new.write_text(f"{time.time_ns()} {' '.join(words)}\n")
    new.chmod(0o644)
    new.rename(RUN / "state")


def greeter():
    return subprocess.run(["pgrep", "-u", "sddm", "-f", "sddm-greeter"], stdout=subprocess.DEVNULL).returncode == 0


def account():
    """fprintd answers for one account at a time: the one that logged in last,
    else the first with a finger enrolled."""
    enrolled = sorted(p.name for p in PRINTS.iterdir() if p.is_dir()) if PRINTS.is_dir() else []
    try:
        last = re.search(r"^User=(.+)$", Path("/var/lib/sddm/state.conf").read_text(), re.M)
    except OSError:
        last = None
    if last and last[1] in enrolled:
        return last[1]
    return enrolled[0] if enrolled else None


class Reader:
    """The reader, claimed for one account until closed."""

    def __init__(self, user):
        self.bus = open_dbus_connection("SYSTEM")
        manager = DBusAddress("/net/reactivated/Fprint/Manager", FPRINT, f"{FPRINT}.Manager")
        reply = self.bus.send_and_get_reply(new_method_call(manager, "GetDefaultDevice"), timeout=15)
        (path,) = unwrap_msg(reply)
        self.device = DBusAddress(path, FPRINT, DEVICE)
        # Results count only from the process that owns fprintd's name: any
        # program may send a signal that looks like one.
        self.results = MatchRule(
            type="signal",
            sender=reply.header.fields[HeaderFields.sender],
            interface=DEVICE,
            member="VerifyStatus",
            path=path,
        )
        unwrap_msg(self.bus.send_and_get_reply(message_bus.AddMatch(self.results), timeout=5))
        self.ask(self.device, "Claim", "s", (user,))

    def ask(self, address, method, signature=None, body=()):
        return unwrap_msg(self.bus.send_and_get_reply(new_method_call(address, method, signature, body), timeout=15))

    def touch(self):
        """Wait for one touch: True, False, or None when the greeter went away."""
        with self.bus.filter(self.results, bufsize=50) as results:
            # "any": otherwise only the first enrolled finger counts.
            self.ask(self.device, "VerifyStart", "s", ("any",))
            done = False
            while not done:
                try:
                    result, done = self.bus.recv_until_filtered(results, timeout=0.5).body
                except TimeoutError:
                    # Give the reader back as soon as someone logs in with the
                    # password: the session's own prompts need it.
                    if not greeter():
                        return None
            self.ask(self.device, "VerifyStop")
        if result == "verify-match":
            return True
        if result == "verify-no-match":
            return False
        raise RuntimeError(f"reader: {result}")

    def close(self):
        # fprintd releases the reader when its client disconnects.
        self.bus.close()


def listen(user):
    """One claim of the reader. Returns when the greeter is gone."""
    reader = Reader(user)
    try:
        while True:
            state("listening")
            matched = reader.touch()
            if matched is None:
                return
            if not matched:
                state("refused")
                continue
            uptime = Path("/proc/uptime").read_text().split(".")[0]
            leave = PASSES / f"user-{user}"
            leave.write_text(uptime)
            state("match", user)
            for _ in range(20):
                if not greeter():
                    return
                time.sleep(0.5)
            leave.unlink(missing_ok=True)
    finally:
        reader.close()


def main():
    RUN.mkdir(mode=0o755, exist_ok=True)
    PASSES.mkdir(mode=0o700, exist_ok=True)
    PASSES.chmod(0o700)
    for old in PASSES.iterdir():
        old.unlink()
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    os.umask(0o077)

    deadline = time.monotonic() + 30
    while not greeter() and time.monotonic() < deadline:
        time.sleep(0.5)
    user = account()
    if user is None:
        return
    try:
        # The reader may fail, for example after a suspend. After a few tries in
        # a row leave it to Enter, which asks through PAM instead.
        failures = 0
        while failures < 5 and greeter():
            started = time.monotonic()
            try:
                listen(user)
            except (DBusErrorResponse, RuntimeError, OSError) as error:
                print(f"{type(error).__name__}: {error}", file=sys.stderr, flush=True)
                failures = 1 if time.monotonic() - started > 60 else failures + 1
                state("off")
                time.sleep(2)
    finally:
        state("off")


main()
