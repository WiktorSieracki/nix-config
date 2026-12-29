# feature notes: fish

*Last updated: 2026-06-26*

## Gotcha: the fish-ssh-agent plugin from fetchFromGitHub needs a network fetch

**Symptom**: a sandboxed build without network (sandbox = true) may fail on
fetchFromGitHub for the `fish-ssh-agent` plugin.
**Cause**: the Nix sandbox has no internet access — the hash must be in the lock or
fetched beforehand.
**Fix**: the SHA256 is hardcoded (`cFroQ7...`), so Nix can verify it and pull it
from a binary cache. If the plugin changes rev, the sha256 must be updated.

## Gotcha: `users.users.wiktor.shell` requires that the wiktor user exists

> **[2026-07-06]** Entry outdated after ADR 0004: the `wiktor` feature was
> dissolved, and `requires` on a login disappeared from the whole graph. See the
> "Shell moved to `meta.users`" entry below.

**Symptom**: the NixOS fish module sets `users.users.wiktor.shell = pkgs.fish`,
which assumes the wiktor user is already defined.
**Cause**: the `wiktor` module creates the user; fish modifies it — without
`wiktor` in `requires` a host might not have the user.
**Fix**: `featureMeta.fish.requires = ["wiktor"]` — the loader hard-fails on an
attempt to enable fish without wiktor.

## 2026-07-06 — Shell moved to `meta.users` (ADR 0004)

**Context:** user features (git, fish, vscode, …) can now land on the list of
multiple accounts (e.g. `work`), so no feature may hardcode a login. `fish.nix` no
longer sets `users.users.<anyone>.shell` — the loader (`mkHostUser`) does, based on
`flake.meta.users.<login>.shell`.

**Consequence for the feature test:** the fish login shell is verified by a
separate mechanism check (`checks.host-users`, `modules/feature-tests.nix`), not by
the `fish` feature test — its only job is to prove the `fish` package and the HM
direnv exist on the test account `tester`, regardless of whether `tester` has fish
as a login shell.

## 2026-11-03 — Own command-not-found handler (`command-not-found.sh`)

**Why:** nix-index only looks up a binary by its exact name, so `hetzner` got a
bare "command not found" even with `hcloud` installed, and its hints use
`nix-env -iA`, which does not fit a flake-managed machine.

> **[2026-12-25]** The costs below are gone, see the "package list" entry.

**Costs, measured on desktopNixos:** `nix search` takes 1.6 s and 50 MB with the
eval cache warm, 22 s and 4.5 GB without it. The cache key is the pinned nixpkgs,
so every nixpkgs bump makes the next miss cold. Hence the 3 s budget and the
background warm-up, which is skipped under 6 GiB of available memory (the VPS
case): there the hint tells you to run `nix search` by hand.

**Limit:** `nix search` matches substrings, so a typo like `ripgrp` finds nothing.

## 2026-12-25 — The handler reads the small nix-index database

**Why:** `nix-locate` decompresses the whole database on every call, so with the
full one (113 MB) each mistyped command cost over a second. The handler only
looks up `/bin/<name>`, which is all the small one (1.8 MB, the one `comma`
uses) contains. `nix-locate` typed by hand still searches the full database.

## 2026-12-25 — The package list is made at build time, not by `nix search`

**Why:** a name no package ships went to `nix search`: 1.2 s every time, 20 s and
4.6 GB after each nixpkgs bump, and nothing at all on the VPS (too little memory).
The nixpkgs of a system generation never changes, so its list of names and
descriptions (1.9 MB) is now a derivation and the handler greps it.

**Cost:** one 9 s, 2.2 GB evaluation per nixpkgs bump, on whichever machine builds
first; `flake.cachePackages` shares the result. If a bump makes `nix search` itself
fail, this derivation fails and so does the system build.

**Differs from `nix search`:** that also matches the hidden prefix
`legacyPackages.x86_64-linux.`, so `age` or `linux` used to match every package.
