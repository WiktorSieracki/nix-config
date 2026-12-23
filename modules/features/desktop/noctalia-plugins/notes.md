# noctalia-plugins — feature notes

## 2026-12-23 — community plugins moved into the repo

`file-search` and `mini-docker` were installed by hand from noctalia's plugin
store. Such an install lives only in `~/.config/noctalia/plugins` of one
machine: the desktop had `file-search`, the laptop did not, although the repo
already shipped `fd` for it on both.

- Update by bumping `rev`/`hash` here, not with noctalia's own "update" button:
  the files are links into the read-only store.
- Files left by a hand install are moved aside as `*.hm-bak` on the first
  activation; the plugin's `settings.json` is kept.
- noctalia scans plugins at startup, so a newly added one shows up after
  noctalia restarts (or the next login).
- Search needs the prefix: `>file cv.pdf`. Plain text searches only apps.
  Hidden directories (so also `~/.config`) are skipped by default.
