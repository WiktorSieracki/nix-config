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
  fingerprint there would also put it in front of the login that unlocks the
  keyring, hence the separate `noctalia` service.
