# cua-driver — notes

## 2026-12-18 — why it replaced computer-use-linux on desktopNixos

Same task set on niri (two monitors, desktopNixos), cua-driver 0.77.0 against
vercel-labs/agent-desktop 1.4.1:

| Task | agent-desktop | cua-driver |
| --- | --- | --- |
| click calculator buttons, no focus change | ok (AT-SPI) | ok (AT-SPI) |
| Polish text into a background editor | ok | ok (`set_value`) |
| keyboard typing into a background window | n/a | refused: niri has no focus-free input route |
| Ctrl+A chord | always refused (consent-dialog guard) | ok with `delivery_mode:"foreground"`, focus handed back after |
| single-window screenshot | refused | refused (niri 26.04 reports no tiled window position) |
| full-screen screenshot | ok | ok (wlr-screencopy) |
| coordinate click | refused | refused while 2 outputs are enabled |

computer-use-linux stays in the repo unused; its own notes cover why it was
picked in 2026-11.

## 2026-12-18 — runtime quirks

- **Native Wayland is opt-in.** Without `CUA_DRIVER_RS_ENABLE_WAYLAND=1` the
  driver takes the X11 routes through XWayland and sees only X11 clients. The
  wrapper sets it.
- **Telemetry is on by default upstream.** The wrapper forces it off
  (`CUA_DRIVER_RS_TELEMETRY_ENABLED`, `CUA_TELEMETRY_ENABLED`, `DO_NOT_TRACK`)
  and disables the update check, whose `update --apply` would curl|bash a new
  binary over the Nix one.
- **`doctor` says "AT-SPI: accessibility bus not reachable" on niri. That is
  wrong**: `call health_report` reports `ax_capability: pass`, and reading and
  acting on GTK4 trees worked.
- **Element tokens live per session.** Each `cua-driver call` is a new session,
  so a token from one `call get_window_state` is stale in the next `call click`.
  Use `run_steps` (targets by role + name) or `run_script` for multi-step work.
  Over MCP the session persists, so this only bites from the shell.
- **Background keyboard input is impossible on niri**: it has no focus-free
  input backend. `type_text`/`hotkey` need `delivery_mode:"foreground"`, which
  activates the window, types through niri's virtual keyboard, then returns
  focus. `set_value` covers text fields without that.

## 2026-12-24 — upstream dropped duplicate tools

cua commit `d28395758` removed `hotkey`, `double_click`, `right_click`,
`move_cursor`, `get_screen_size`, `get_cursor_position`, `zoom` and `page`, and
`recording` left the default MCP tools. Use `press_key` for chords, `click` for
other clicks, `get_desktop_state` for display and pointer data and the `browser`
tool for pages. Older entries here and in `modules/hosts/sandbox/notes.md` still
say `hotkey`.

## 2026-12-25 — the skill is a copy, not a path into the cua input

`inputs.cua + "/libs/cua-driver/…"` is a path inside the input's store path
(`…-source`, 380 MB). Any store path that refers to it keeps the whole input in
the closure, and the desktop's home-files did exactly that for the 12-file skill.
`agentSkillsLib.links` now copies each skill with `builtins.path` first (named
`skill-<name>`, about 290 KB for this one), so the closure holds the copy only.
Measured on desktopNixos' home-files: closure 13917 MiB → 13549 MiB, and
the input's store path is no longer referenced by any output. The directory
contents are byte-identical (`diff -r`). The shared test asserts the link
resolves to a `skill-*` store path, which fails on the old code.
