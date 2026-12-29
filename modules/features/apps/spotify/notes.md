# spotify — feature notes

2026-06-26: Added featureMeta + a feature test.

The feature uses only `homeManager.spotify` (no nixos module) — it requires `["wiktor"]`.
Spicetify-nix wraps the Spotify binary and exposes it as `spotify` in the user's HM profile.
The feature test requires `nixpkgs.config.allowUnfree = true` in the VM's extra modules — spotify is unfree.

Symptom: The VM eval may hang if spicetify tries to fetch resources from the internet during HM activation.
Cause: During `home-manager-wiktor.service`, spicetify may try to reach the Spotify CDN.
Fix: Not observed in headless tests so far; if it happens, add `networking.firewall.allowedTCPPorts` or stub an HTTP server.

## 2026-10-07 — `betterGenres` removed upstream

**Symptom:** after a `nix flake update`, eval fails with
`error: attribute 'betterGenres' missing` at `spotify.nix:21`.

**Cause:** spicetify-nix dropped the `betterGenres` extension from
`legacyPackages.<system>.extensions`; the upstream community extension is gone,
and there is no renamed replacement in the current attribute set.

**Fix:** removed it from `enabledExtensions`. `adblock`, `keyboardShortcut` and
`volumePercentage` are unaffected. Extension names there are an unpinned upstream
surface — expect the same breakage shape on future input bumps.

## 2026-12-25 — disk cache limit (client 1.2.95)

What is under `~/.cache/spotify`:

| Directory | What | Bounded by |
| --- | --- | --- |
| `Browser/Cache` | HTTP cache of the client's own UI | `--disk-cache-size` (set here, 512 MiB) |
| `Default/Cache` | HTTP cache of CEF's default profile; the UI used to live there | the same flag, but only when something writes to it |
| `Data` | streamed audio | `storage.size` in `~/.config/spotify/prefs` (not set, see below) |
| `Storage` | default `storage.last-location`, where offline downloads go | never touch |

- The client passes Chromium switches on to CEF. `spotifyLaunchFlags` of
  spicetify-nix does **not** do that for a normal start (only spicetify's own
  `restart` reads it), hence the wrapper.
- The limit is per profile, in bytes. A cache already over it shrinks on the
  first write after a restart. Without the flag the ceiling is Chromium's own,
  which depends on free disk space and was above 700 MiB here.
- An untouched `Default/Cache` from before the UI moved to `Browser` therefore
  stays at its old size. Nothing here deletes it. By hand, with Spotify closed,
  only that `Cache` directory is safe to remove: cookies and local storage are
  its siblings.
- `storage.size` (MB) is [documented](https://wiki.archlinux.org/title/Spotify)
  and the binary still knows the key, but whether it can evict downloads cannot
  be tested without a Premium login, so it is left alone.
- To reproduce without an account: private HOME and network namespace, headless
  sway, `--remote-debugging-port`, then CDP `Network.loadNetworkResource` from
  the login page (that is the `Browser` profile; a tab opened by CDP lands in
  `Default`) against a local server sending cacheable files. Spotify refuses to
  navigate to foreign URLs and opens them in the system browser.
