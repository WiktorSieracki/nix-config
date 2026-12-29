# agent-workspace-linux — notes

## 2026-11-11 — why, next to computer-use-linux

`computer-use-linux` drives the real desktop: one pointer (`/dev/uinput`) and
one keyboard focus shared with the human, so while the agent works you can't.
On the first try its typed text even landed in the T3 chat box, because T3 took
focus back between two calls. agent-workspace-linux gives the agent its own
hidden Xvfb + Openbox display instead. The human watches through the GPUI
viewer, which a niri window rule pins to the named workspace `agent` (on the
right monitor on desktopNixos, see `hosts/desktop-nixos/sandbox-window.nix`),
unfocused.

## 2026-11-11 — packaging

- Built from source. The Cargo.lock pins gpui from zed's git; `cargoHash`
  (fetchCargoVendor) handles the git deps without `outputHashes`. A cold
  build takes a long while (fat LTO over gpui).
- `doCheck = false`: the suite starts real X/Wayland sessions and buses.
- The wrapper borrows `WAYLAND_DISPLAY`/`DISPLAY`/`NIRI_SOCKET` from
  `systemctl --user show-environment` when they are missing. t3code starts
  agent sessions without them, and without them the auto-opened viewer has
  nowhere to draw.

## 2026-11-11 — driving Pinta in the workspace (what bit)

- **Move the pointer before a drag.** The first `workspace drag` after picking
  a tool was dropped. With the gradient tool, the second drag then grabbed
  the first one's handle and collapsed it into a flat fill. `move-pointer` to
  the start point first makes every drag land.
- **Pinta 3 shapes and gradients stay editable** until Return (or a tool
  switch) finalizes them. A new drag that starts on an old handle edits the
  old shape.
- **Ctrl+Shift+A is not "deselect"** in this Pinta; it changed the zoom. To
  drop a selection, click on the canvas with a selection tool. Ctrl+B is
  Best Fit.
- **`xdotool type` drops characters outside the keymap** (`·` vanished).
  `wtype` on the real desktop typed it fine.
- **Keyboard chords work here** (xdotool on the private display). On the real
  niri desktop, computer-use-linux's `press_key` fails: it insists on the
  RemoteDesktop portal, which niri refuses.

## 2026-11-11 — the bar capsule replaced the viewer workspace

The first cut pinned the GPUI viewer to a named niri workspace `agent`. The
user found it hidden in an odd place (the right monitor showed another
workspace, and a rule that never steals focus also never shows anything). Now:

- The MCP runs with `--headless`, so no viewer window ever opens by itself.
- `noctalia-plugin/` adds `plugin:agent-workspace` to the bar, next to
  todoist. It is invisible until a workspace runs, then shows "agent working"
  (pulsing dot: an action in the last 10 s), "agent idle" or "agent paused".
  Click → panel with a ~1 fps live preview, the last action, Pause/Resume,
  Stop and "Open viewer" (the full GPUI viewer, on demand).
- `agent-workspace-bar` (the helper) is the plugin's only way in. It reads
  `workspace list` plus each workspace's `events.jsonl`, taking the paths from
  the daemon's manifest. `XDG_RUNTIME_DIR` under `su -` in the VM test was not
  the daemon's, and guessing it returned `last: null`. `list`/`status` add no
  events. The panel's own screenshots do (kind `screenshot`), so the helper
  drops those whose path mentions `bar-frame`. Otherwise an open panel would
  read as "agent working" forever.
- Pause writes `$XDG_RUNTIME_DIR/agent-workspace-linux/mcp-control.json`, the
  same file the viewer's buttons write. While it says `paused`, the daemon
  refuses mutating MCP calls.

## 2026-12-24 — 0.8.0: AT-SPI path, empty workspaces stop themselves

- 0.7.0 added `workspace_ui_*` (AT-SPI on a bus private to the workspace). It
  looks for the registry's service file under `/usr/share` and, when it is
  missing, starts without accessibility and says nothing. `postPatch` points it
  at `at-spi2-core` in the store.
- Since 0.6.6 a workspace in which nothing has run for 30 minutes stops, so the
  bar capsule can disappear by itself. `AGENT_WORKSPACE_EMPTY_TIMEOUT_SECONDS=0`
  turns that off.
- Since 0.6.5 the pinned gpui needs Rust 1.100. With nixpkgs' default 1.99 the
  build stops at "use of unstable library feature `drop_guard`", so the package
  is built with `rustPackages_1_100`.

## 2026-12-29 — 0.8.3: the registry path is a setting

The AT-SPI registry can now be named with `AGENT_WORKSPACE_ATSPI_REGISTRY`, so
the wrapper sets it and the 0.8.0 `postPatch` is gone. A wrong path is reported
in the daemon log and in the workspace status instead of being skipped silently.
