# feature notes — nodejs

## 2026-06-26

No known gotchas. The feature is purely system (nixos); `node` and `pnpm` land on PATH via `environment.systemPackages`.

## 2026-12-25 — weekly `pnpm store prune`, nothing for npm

- Removes store files with no other hard link, global-virtual-store entries no registered project links, and `pnpm dlx` installs older than the unit's 30 days. pnpm 12 locks the store against its own installs; older pnpm versions take no lock.
- A `dlx` install is reused for one day by default, so one older than 30 days can only be in use by a process that has run that long.
- A project that copies from the store instead of linking (another filesystem) keeps working, but the next install downloads again.
- Measured on the desktop (read-only estimate, pnpm 12.9.0): 1.2 GB of 12 GB. The rest is linked from projects. An old `store/v10` is left alone.
- `npm cache verify` is left out: npm 11 keeps two response variants under one key, verify keeps one, and `npm exec --offline` then fails with `ENOTCACHED`. It also takes no lock and deletes `tmp/`.
- `~/.npm/_npx` is left out: nothing updates a timestamp on use and no lock is held while the program runs, so an age rule could delete a running server.
- `pnpm cache prune` only removes metadata directories in a format pnpm can no longer read, so it frees about nothing.
