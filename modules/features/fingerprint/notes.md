# feature notes: fingerprint

The reader in the laptop (Dell Vostro 3500) is a Goodix `27c6:538d`. Neither
upstream libfprint nor Dell's driver in nixpkgs (`libfprint-2-tod1-goodix`)
supports it; the driver comes from the `lbssousa/libfprint` fork.

## Gotchas

**2026-12-26**

- The sensor talks TLS with a key stored in it. The driver knows only the
  all-zero key and otherwise fails with `Invalid device PSK`. Windows stores a
  key of its own, so booting Windows may make the reader unusable here again.
- The zero key is public and matching happens on the computer: this is
  convenience, not strong security.
- `goodix-fp-dump` fails at the first command with `Invalid message protocol`:
  the sensor drops the first ACK of every session. Send throw-away version
  queries first.
- noctalia's lock screen uses the PAM service `login` by default. Enabling the
  fingerprint there would also put it in front of a tty login, hence the separate `noctalia` service.

## Recognition measured on the laptop (2026-12-26)

Right index finger, one session, each driver enrolled from scratch:

| Driver                              | Own finger | Other fingers accepted |
| ----------------------------------- | ---------- | ---------------------- |
| lbssousa, one finger enrolled       | 3 / 5      | 0 / 5                  |
| lbssousa, a second finger enrolled  | 2 / 10     | 0 / 5                  |
| huntervcx (own matcher, learning)   | 2 / 10     | 0 / 5                  |

- Most rejections score exactly 0, not just under the threshold of 24, so a
  lower threshold would not help. Likely the touch lands on a part of the finger
  the enrollment did not cover: the sensor sees 3.4 x 4.2 mm.
- lbssousa learns the sensor's fixed pattern from the *other* enrolled fingers.
  Enrolling a second finger to get that calibration changed nothing measurable.
- huntervcx needs OpenCV (+164 MB), a libfprint header installed by hand and
  `FP_DEVICE_RETRY_TOO_FAST` added for fprintd 1.94.5.

## Preparing the reader (done 2026-12-26)

The key can only be written in the bootloader, so the stock firmware is erased
and written again. It fails at `Invalid device PSK` when Windows took the reader
back; then, on the charger and with the lid open:

```bash
tool=$(nix build .#fingerprint-prepare --no-link --print-out-paths)/bin/fingerprint-prepare
sudo systemctl stop fprintd
sudo $tool status    # read only; "known key: False" means it has to be prepared
sudo $tool prepare   # interrupted halfway: run it again, it resumes
```

## Lock screen (tested in a VM, 2026-12-27)

noctalia needs `autoStartAuth` and `allowPasswordWithFprintd` to listen for a
finger and still take a password. Both settings are shared with hosts without a
reader. With a real session and keyboard, on both kinds of host: a wrong password
stays locked and the right one unlocks, also after three foreign fingers. `wtype`
under headless sway does not reach the lock screen, not even on the old settings.

Not tried on the laptop yet: the lock screen after suspend.

## Logging in with the finger (2026-12-27)

At the login screen (SDDM) a touch is enough, and a password can be typed at any
time. SDDM itself starts PAM only once something is submitted and then does one
attempt at a time, so waiting for a finger there would block the password.
Instead `fingerprint-login.service` (`listen.py`) holds the reader while the
greeter is up:

1. A recognised finger leaves a pass in `/run/fingerprint-login/pass` (root only).
2. The `sddm-theme` greeter sees `match` in the public `state` file and logs in
   with an empty password.
3. PAM (`take-pass.sh`) takes the pass: once, and only within 10 seconds.

The listener trusts results only from the process that owns fprintd's bus name;
any program may send a signal that looks like one. The VM test forges one.

If the listener is off (the reader failed five times in a row, or the greeter is
not ours), Enter on an empty field asks through PAM: five touches or 15 seconds.

The listener asks for "any" finger; otherwise fprintd compares with the first
enrolled one only. That needs a driver that can identify, which the Goodix one
can. libfprint's virtual reader cannot and picks one finger at random, so the VM
test enrolls a single finger; several fingers are not covered by it.

On the real reader five minutes of waiting gave no error, and it is ready again
about a second after a touch.

A finger carries no password, so the login keyring stays locked and the first
program that wants a secret asks for it. Once per account:

```bash
fingerprint-keyring          # asks for the login password, stores it
fingerprint-keyring remove   # back to being asked
```

- The password goes to `~/.config/fingerprint/login-keyring.cred`, encrypted by
  the TPM and a key only root can read. It does not open on another machine. It
  does not protect against someone who gets into the account, or who changes the
  system on the unencrypted disk of the whole stolen laptop.
- After a password change run it again. The same goes for a cleared TPM: the
  keyring then simply asks, nothing is lost.
- `gnome-keyring-daemon --unlock` starts a second daemon instead of unlocking the
  running one, hence `unlock-keyring.py`.
- SDDM reports every refused touch as a failed login while PAM keeps waiting.
  The `sddm-theme` greeter tells the two apart; the stock one says "failed" early.
