# feature notes: niri

*Last updated: 2026-12-23*

## Gotcha: noctalia IPC binds must not bake a store path (2026-08-22)

**Symptom**: after a few `nh os switch`, `Mod+Space`/`Mod+P` silently do nothing
while every other bind works; a fresh login fixes it.
**Cause**: the binds used to call `<store>/bin/noctalia-shell ipc …`. quickshell
matches the running instance by its `-p <pkg>/share/noctalia-shell` config path,
so an IPC client from another generation prints "No running instances" (exit
255) and niri ignores spawn-sh exit codes. The running noctalia is spawned once
at login and never restarted, while the loaded niri config can be newer (manual
`load-config-file --path …`) — the pair drifts.
**Fix**: binds and hooks go through `noctalia-ipc` (noctalia.nix), which greps
the running quickshell's `-p` path and execs *that* build's client — resolution
happens at invocation time, so client and instance can never diverge. Falls back
to `noctalia-shell` on PATH when no instance is running.

## Gotcha: screenshot-to-clipboard needs wl-clipboard for non-Wayland consumers

**Symptom** (2026-07-26): `Print` takes a screenshot and Wayland apps can paste
it, but pasting into Claude Code in the terminal yields nothing — it reports an
empty clipboard.
**Cause**: niri's screenshot action offers the PNG over the Wayland data-device
protocol, which only Wayland-native clients speak. Terminal programs shell out
to a CLI instead — Claude Code runs `wl-paste --type image/png`, falling back to
`xclip -selection clipboard -t image/png -o`. Neither binary was installed, so
the read failed silently and looked like "no picture in clipboard".
**Fix**: `wl-clipboard` is in the niri feature's `environment.systemPackages`,
asserted by the feature test. Note this is *not* a screenshot bug — the image
was on the clipboard the whole time; only the reader was missing.

## Gotcha: the feature test doesn't start the compositor (no GPU in the VM)

**Symptom**: a headless `nixosTest` can't display a Wayland session — the VM
starts without a GPU, and `niri` launched as a program crashes.
**Cause**: niri needs a working Wayland EGL / GPU.
**Fix**: the feature test only checks that the `niri` binary is on PATH (the
package installed by `programs.niri.enable`). Full compositor smoke tests need
`virtio-vga-gl` and are done manually by a human (the `vm` host).

## niri is built per host, from the enabled features (2026-12-24)

There is no `packages.myNiri` any more. `niri.nix` builds the wrapped package
inside the NixOS module from `enabledFeatures` (a module argument set by
`loadHost` and `mkFeatureTest`) and keeps only contributions whose owner — the
part of the attribute name before `/`, e.g. `"niri/scratchpad"` → `niri` — is
enabled. Before, one package for everybody put the binds and the programs of
disabled features on every host.

**Gotcha**: name a new `flake.niriBinds` entry after its feature. A typo would
silently drop the binds, so `feature-coverage` rejects unknown owners.

**Sizes on the day of the change** (closure, was 6.5 GiB everywhere): desktop
6.0, laptop 5.3, vm 3.7. What is left is mostly what the always-present binds
start (noctalia, firefox, nautilus, ghostty) and is on those hosts anyway.

## Gotcha: ScreenCast portal must be gnome, not wlr (2026-08-06)

**Symptom**: any screen share (Discord, Firefox `getDisplayMedia`) delivers a
single frozen frame instead of live video.
**Cause**: `xdg.portal.config.niri` routed
`org.freedesktop.impl.portal.ScreenCast` to `wlr`. xdg-desktop-portal-wlr talks
wlr-screencopy, and on niri the resulting stream never advances past its first
frame. This override also deviated from the nixpkgs niri module's default
(`gnome`).
**Fix**: route ScreenCast to `gnome` and add `xdg-desktop-portal-gnome` to
`extraPortals`. niri implements the `org.gnome.Mutter.ScreenCast` D-Bus API for
exactly this backend (`busctl --user list | grep Mutter` shows niri owning it).
Screenshot stays on `wlr` deliberately — it grabs without an interactive picker,
which the gnome backend would force.
Full context, including the Electron/XWayland half of the same bug, is in
`modules/features/apps/discord/notes.md`.

## Gotcha: keep-awake is runtime-only state, re-armed by the startup hook (2026-08-29)

**Symptom**: the machine dims the screens after 10 min and locks after 11 min
(`idle.screenOffTimeout` / `lockTimeout`), and the KeepAwake toggle that stops it
has to be clicked again after every login.
**Cause**: noctalia's manual idle inhibitor lives in `IdleInhibitorService`'s
`activeInhibitors` list only — there is no `settings.json` key for it, so a
declarative wrapper-modules setting cannot express "start inhibited". While
active, the shell binds a native Wayland `IdleInhibitor` per screen, which stops
niri's `ext-idle-notify-v1` clock and therefore `IdleService` entirely.
**Fix**: on a host with `noctalia.keepAwake = true` (the desktop, the sandbox)
`hooks.startup` (noctalia.nix) calls `noctalia-ipc call idleInhibitor enable`
after pinning the wallpaper, so every session starts inhibited; the bar /
control-center toggle still turns it off for the rest of the session. The idle
timeouts are deliberately left enabled so that toggle has something to re-arm.
**Since 2026-12-28** this is off by default: the hook used to run on every host,
so the laptop never blanked or locked itself (#75). The noctalia package is
shared, so the option only creates `/etc/noctalia/keep-awake`, which the hook
looks for.

## Gotcha: the scratchpad workspace must not be permanent (2026-12-23)

**Symptom**: hiding the floating terminal (`Mod+Shift+Return`) could do nothing.
**Cause**: niri has no minimize, so hidden windows sit on a `scratch` workspace.
Declared in the config, it is an ordinary workspace reachable with `Mod+<n>`;
while working on it, "hide" moved the window to where it already was.
**Fix**: `scratchpad.sh` names the trailing empty workspace on demand and drops
the name once it is empty. Hidden windows remain visible in the overview: niri
has no hidden workspaces (niri discussion #2574).
**Testing**: run it in niri nested in a headless sway, with a private
`XDG_RUNTIME_DIR` under `dbus-run-session` (without a session bus ghostty gets the app-id
`GTK Application`, so the script never finds it). `wtype` keys did not reach
niri's binds there; call the script directly.
Export `XDG_SESSION_TYPE=wayland` there too: without it Electron looks for X11
and crashes, and systemd-coredump briefly fills tens of GB of disk with the dump.

## Gotcha: `scratchpad toggle` must exec the app, not background it (2026-12-23)

**Symptom**: Todoist started by the toggle vanished as soon as its window opened.
**Cause**: it runs in an FHS sandbox (`bwrap --die-with-parent`), so it is killed
when the process that launched it exits.
**Fix**: the script execs the app and leaves only the startup lock in the background.

## Gotcha: wf-recorder hangs on a still screen (2026-12-23)

**Symptom**: recording a region where nothing moves wrote no file and ignored
SIGINT.
**Cause**: by default it waits for screen damage before taking the next frame.
**Fix**: `screen-tools.sh` records with `--no-damage --framerate 30`.

## The shortcut list runs in foot, not ghostty (2026-12-23)

Time from the key press until the window is mapped, measured in nested niri:
ghostty about 200 ms (GTK startup; over 400 ms the first time), foot about 40 ms.
The list is opened to be glanced at, so it deviates from the default terminal.

## Screen recording encodes on the NVIDIA card when it can (2026-12-25)

`screen-tools.sh` starts the recording with `h264_nvenc`. There is no separate
probe: wf-recorder opens the encoder before it creates the file, so a failure
(driver mismatch, session limit, memory, region under about 145x49 or wider than
4096) ends it with an error and no file, and the script starts again with
libx264, about 0.2 s later (measured: 0.3 s from the shortcut to the first frame,
0.1 s when the card works). Without `/dev/nvidiactl` it uses libx264 at once.
**`-x bgr0`, not `yuv420p`**: the card converts the colors itself. That saves
processor time, and the file says how its colors are coded. The libx264 path
marks limited-range colors as full range, so black plays back as dark gray.
**Limit**: what remains is wf-recorder copying every frame through main memory.
Only its VAAPI path avoids that; it is untested here.
**Stopping**: the second key press signals the recording run (USR1), not
wf-recorder, so a stop also counts while NVENC fails to start.
**An encoder that dies mid-recording** does not end wf-recorder: it logs `error
sending a frame for encoding` per lost frame and exits 0, like after a normal
stop. The script reads its log for that and says that the recording ended early.
