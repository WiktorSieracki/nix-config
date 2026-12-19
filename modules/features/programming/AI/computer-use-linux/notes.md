# computer-use-linux — notes

## 2026-11-11 — why this and not the built-in `computer-use`

Claude Code's built-in `computer-use` MCP server (enabled in `/mcp`) is
macOS-only in the CLI; the docs say outright it is not available on Linux.
agent-sh/computer-use-linux (MIT, Rust) is the community server that covers
niri: `niri msg`/IPC for windows, the screenshot portal (routed to `wlr` in
`niri.nix`, so no picker), `/dev/uinput` for the pointer, `wtype` for text.

The upstream Claude plugin (`claude plugin install …`) downloads prebuilt
binaries into a private cache. This feature builds from source instead and
writes the stdio server into `~/.claude.json` (user scope) on activation.

## 2026-11-11 — build: checkPhase disabled

34 of ~740 unit tests fail inside the nix build sandbox: they need a session
D-Bus, a private root-owned sticky `/tmp`, or socket paths shorter than the
`/build/...` ones. The other ~700 pass. The feature test covers the binary
instead (doctor, MCP initialize + tools/list).

## 2026-11-11 — runtime pieces the server needs

- **AT-SPI bus** — `services.gnome.at-spi2-core.enable`; without it
  `org.a11y.Bus` is "not activatable" and doctor reports
  `can_build_accessibility_tree = false`.
- **`toolkit-accessibility`** (dconf) — makes GTK/Chromium apps publish their
  tree; it is what upstream's `computer-use-linux setup` flips at runtime.
  Qt apps additionally need `QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1`.
- **`/dev/uinput`** — root-only by default. A `uaccess` udev rule gives the
  active-seat user an ACL, so no group membership is needed. Security cost: any
  process of the logged-in user can synthesize input (same as the `uinput`
  group). The rule must sort before `73-seat-late.rules`.
- **`NIRI_SOCKET`** — the server finds it from its parent processes or the
  systemd user environment even when the MCP host does not pass it, so it works
  under t3code's sessions too.
