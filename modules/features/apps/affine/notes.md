# affine — feature notes

2026-06-26: Added featureMeta + a feature test.

No known gotchas. The `affine` package in nixpkgs has no `meta.mainProgram` set, but the binary is `affine` (matching `pname`).

## 2026-12-29 — built with Node 22

nixpkgs unpinned the Node that builds affine (NixOS/nixpkgs#598003) and moved its
default to 26. With 26 the build "succeeds" with no app: electron-forge ends
right after "Finalizing package" with exit code 0, and `installPhase` then finds
no `out/stable/AFFiNE-linux-x64`. The feature passes `nodejs_22`, the version
nixpkgs pinned before. Try without it when affine or electron-forge is updated.
