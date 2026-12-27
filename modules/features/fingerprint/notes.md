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

At the login screen (SDDM): Enter on an empty password field, then the finger.
Five touches or 15 seconds, after that the field is back. A typed password never
waits for the reader. SDDM starts PAM only once something is submitted, so the
reader cannot listen on its own there.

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
