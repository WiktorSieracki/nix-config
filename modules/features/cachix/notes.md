# feature notes — cachix

## 2026-07-04

- The `wiktor-nixos` cache (public, free tier = 5 GB) already existed earlier:
  the CI workflows (since 2026-12-24 only `feature-tests.yaml`) push to it via
  `cachix/cachix-action` with a token in GitHub secrets (`CACHIX_AUTH_TOKEN`).
  This feature adds the machine side: pull (substituter) + push (`cache-push`).
- (Superseded below.) `cache-push` pushes **only unsigned paths** of the binary cache — i.e. exactly
  what the machine built itself (unfree vscode/cursor repacks, overridden drvs).
  Paths signed by cache.nixos.org / numtide can
  always be re-fetched, and pushing them would burn the free 5 GB.
- Write token: `sops secrets.yaml` → key `cachixAuthToken` (owner wiktor, lands
  in `/run/secrets/cachixAuthToken`). The repo holds a `CHANGE_ME` placeholder
  which the script rejects with a readable message. After swapping the token you
  must re-activate the system (`nh os test`) so sops-nix refreshes `/run/secrets`.

## 2026-12-24 (#120): only free packages

Until now everything a CI job or this machine built was uploaded, including
repackaged Discord, Slack, Chrome, Todoist and Spotify. We may use those, not
redistribute them, so the earlier decision to accept it is reversed: CI and
`cache-push` upload only `flake.cachePackages` (modules/cache-packages.nix) and
test results. What we compile and nobody caches is little: T3 Code (2.5 GiB
unpacked) and agent-workspace-linux. Unfree programs are now repacked wherever
they are needed, from the vendor's download.

Files uploaded before that stay until Cachix evicts the least recently used
ones, or someone deletes them on app.cachix.org.

## 2026-12-28 (#84): `--json-format 1`

`nix path-info --json` without a format is deprecated. Format 1 has full store
paths as top-level keys, which the `jq` filter reads; format 2 nests them under
`info`. An older Nix may not know the flag; checked with 2.35.6 (hosts) and
present in 2.34.8. On the CI runner `cache-push.sh` runs with the installer's Nix
(2.35.4 on this date). `cache-push --dry-run` prints what
would be uploaded, without a token.
