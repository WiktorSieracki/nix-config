# noctalia — feature notes

## 2026-12-23 — noctalia-shell pinned to an old nixpkgs

**Symptom:** the weekly `flake.lock` update failed to evaluate every host with
niri: `'noctalia-shell' has been removed because it is no longer maintained,
consider using 'noctalia' (v5) instead`. No update got in after 2026-10-06.

**Cause:** nixpkgs removed `noctalia-shell` (v4) and `noctalia-qs` on 2026-10-22.
The wrapper module defaults to `pkgs.noctalia-shell`.

**Workaround:** `package` comes from the `nixpkgs-noctalia` input, pinned by
commit to the nixpkgs we ran before the removal. It is still the v4.7.7 build
from cache.nixos.org, with its own Qt.

**Watch out:** this old build loads the *new* system's graphics drivers. That
works while both nixpkgs have the same glibc (2.44 on 2026-12-23). When nixpkgs
moves to a newer glibc, the bar may stop starting even though everything
evaluates and builds. Check that before merging such an update. The lasting fix
is the move to v5 (issue #87), which removes the input and this note's reason.
