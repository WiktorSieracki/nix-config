# feature notes: nix

*Last updated: 2026-12-25*

## Gotcha: `nix shell nixpkgs#pkg` still needs `--impure` for unfree

**Symptom**: even though `nixpkgs.config.allowUnfree = true` is set in this feature,
`nix shell nixpkgs#obsidian` and other commands that reference `nixpkgs#...`
directly (rather than packages from this flake) still reject unfree.
**Cause**: system-level `allowUnfree` applies only to packages built *by this flake*
(systemPackages, home.packages). Ad hoc `nix shell`/`nix run nixpkgs#...` evaluates
`legacyPackages` from a separate, pure invocation of the nixpkgs flake, which
doesn't see the system config.
**Fix**: added `NIXPKGS_ALLOW_UNFREE=1` to `environment.sessionVariables`. Legacy
`nix-shell -p`/`nix-env` are impure by default, so they see this variable right
away. Flake commands (`nix shell/run nixpkgs#...`) still need a manual `--impure`,
because flakes are pure by default and don't read environment variables without that
flag — there's no declarative way around it for ad hoc references to `nixpkgs#...`
outside this flake.

**Note**: an attempt to add `flake.modules.homeManager.nix` (to write
`~/.config/nixpkgs/config.nix`) broke host validation — `nix` is a `system` feature
(shared by `wiktor` and `work`), and the HM half of a feature can only attach to
per-user features.

## Gotcha: the `nix` binary is part of Core, not this feature

**Symptom**: the assertion `nix --version` may be a false positive — `nix` comes from
the Core floor, not from this feature.
**Cause**: NixOS always has `nix` installed as part of the system.
**Fix**: the feature test asserts `alejandra --version` and `nh --version`, which are
actually added by this feature to `environment.systemPackages`.

## Why `min-free` and not a stricter weekly cleanup (2026-12-25)

Measured on a workstation store of 107 GiB (each inode counted once), 18
versions, read only:

| Policy | Deletable |
| --- | --- |
| unrooted paths only, every version kept | 34.9 GiB |
| `--keep-since 14d --keep 5` (what we have) | 35.0 GiB |
| 7d or 3d, keep 5 or 3 | 35.0 GiB |
| 1d or 0d, keep 3 | 38.1 GiB |
| only the current and the booted version | 73.8 GiB |

- Versions built from one `flake.lock` share almost everything. A shorter
  `--keep-since` frees nothing until the last version from before a lock update
  goes, so it costs rollback targets for no space.
- The rest was garbage from builds: 3 to 11 GiB of new unrooted paths a day.
  The weekly run lets it pile up; `min-free` deletes it when space is short.
- It bounds the garbage, it does not shrink what is rooted. When versions and
  `result` links alone fill the disk, only `nh clean` helps. A disk filled by
  something else is noticed at the next build or download, not before.
- `keep-derivations = false` would free 0.3 GiB. Hard links already save 28 GiB,
  and the nightly `nix-optimise` is enough for that.

How it works in Nix 2.35.6 (`LocalStore::autoGC`, `Worker::run`): the check runs
before a path is added and every 10 seconds or less during a build. Paths a
running build uses are temporary roots. The output of `nix build --no-link` is
not a root once the command ends, so it can disappear at the next low-space
build; use an out-link for something you still need.

The numbers are absolute, so they have to suit the smallest disk (40 GB). A
limit the machine is under in normal use would start a collection in every
build. The live ISO and the sandbox switch it off for that reason.

Any symlink made by `nix build -o` is a root wherever it is. One forgotten in
`/tmp` that points at an old system keeps about 36 GiB alive even when its
version is gone from the profile. `nh clean` (4.5.2) drops such links after 14
days only when they are named `result` or `result-…`; `-o sys` stays until the
link itself is deleted.
