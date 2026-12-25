# feature notes — python

## 2026-06-26

Symptom: `python3 --version` may not find Python if `python314` is installed without a `python3` wrapper.
Cause: nixpkgs `python314` installs `python3.14` and `python3` as symlinks in the same derivation, so `python3` should be on PATH.
Fix: If the feature test fails on `python3 --version`, change the assertion to `python3.14 --version` — that's the canonical binary of the `python314` package.

## 2026-12-25 — weekly `uv cache prune`

- What it removes: cache buckets the current uv no longer reads, cached `uv run --with` / `uvx` environments, build environments and archives nothing points to. After a uv update that renames buckets, that is most of the old cache: the next install downloads again.
- Venvs and `uv tool` installs hard link from the cache, so they survive. A project that sets `link-mode = "symlink"` would break.
- Every uv process holds a shared lock on the cache while its child runs, so a long-running `uvx` server means the unit skips that week. Never add `--force`.
- Measured on the desktop (read-only estimate, uv 0.13.13): 5.9 GB of 14 GB.
