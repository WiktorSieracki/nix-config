# pokexgames — feature notes

## 2026-10-24 — packaging

- Download URL found in the support SPA's `partials/download` template
  (`https://support.pokexgames.com/partials/download`):
  `https://download.pokexgames.com/pxg-linux.zip` (Windows `pxg-setup.exe` sits
  next to it). The website itself only links `/signup`.
- The zip is **unversioned** — upstream overwrites it in place. When they do, a
  fresh build fails with a hash mismatch; refresh with
  `nix store prefetch-file https://download.pokexgames.com/pxg-linux.zip` and
  update `hash`. Installed machines are unaffected (the store path stays alive
  through the launcher), and an old zip is fine because it is only a bootstrap.
- The client self-updates into the directory it runs from (~870 MB after the
  first update vs ~100 MB in the zip), so it cannot run from the store. The
  launcher unpacks once into `$XDG_DATA_HOME/pokexgames` and runs from there;
  settings land in `mydata/`. Deleting that dir = clean reinstall.
- `pxgme-linux` is a glibc/SDL OTClient fork: NEEDED is only fontconfig + libc;
  GL/EGL/Vulkan, X11/Wayland, Pulse/ALSA, dbus and udev are dlopen'd (list via
  `strings pxgme-linux | grep '\.so'`), hence `buildFHSEnv` rather than
  autoPatchelf. Audio goes through a bundled OpenAL Soft.
- Verified on desktopNixos (niri, NVIDIA): window opens as app-id
  `pxgme-linux`, OGL2 painter on the RTX 4060 Ti, audio devices enumerated.
  The many `not found` texture/sound errors on the very first start are the
  pre-update asset set — the wiki says to restart the client after its first
  update.
- First login on a new machine sends an authorization email to the account's
  address (once per computer).

## 2026-11-20 — clicking the launcher sometimes does nothing

- Cause: `buildFHSEnv` passes `--die-with-parent` to bwrap by default, which
  sets `PR_SET_PDEATHSIG(SIGKILL)`. niri (systemd build) spawns via a double
  fork whose intermediate child waits until the transient `app-niri-*.scope`
  is created over D-Bus and only then exits. When bwrap arms the death signal
  before that exit, bwrap + the game are SIGKILLed silently: a scope shows up
  in `journalctl --user`, but no `clientlog-*.log` and no window. Spawning via
  `sh -c pokexgames` (or under strace) usually wins the race, which is why it
  looked random. Upstream: niri-wm/niri#3482, containers/bubblewrap#692.
  Fix: `dieWithParent = false`.
- The client drops its own `~/.local/share/applications/pxgme.desktop`
  (Exec = the raw `pxgme-linux`), a second "PokeXGames" entry in the launcher.
  It runs outside the FHS env, so on NixOS it never starts. The launcher now
  overwrites it with a `Hidden=true` stub on every start; the client writes the
  file only when it is missing (it was dated 2026-10-24, the first start).
- On a niri logout the client does not exit: it stays alive without a window
  (seen 2026-11-20, killed by hand). Kill leftover `pxgme-linux` after a
  relogin if the game misbehaves.

## 2026-12-25 — the game held shutdowns for 90 s

- Desktop journal, 30 Oct – 21 Nov: 10 of 84 shutdowns took 90.8–91.6 s
  instead of about 2.7 s. `pxgme-linux` ignored SIGTERM until systemd's default
  stop timeout and SIGKILL (8 times in `niri.service`'s cgroup, twice in an
  `app-niri-pokexgames-*.scope`).
- **The bug is dormant, not fixed upstream.** Since about 25 Nov the
  self-updated client segfaults about 5 s after the stop, so shutdowns take
  5–6.7 s. Any client update can bring the hang back.
- The hang reproduces with the client from the pinned zip when its display is
  gone before the stop. With the display alive it saves its settings and exits
  in about 0.2 s.
- The launcher therefore starts everything in `app-pokexgames-<pid>.scope` with
  `TimeoutStopSec=5s`: far above a healthy exit (0.2 s with a fresh profile),
  and about where the current client segfaults anyway. `PartOf=` and `After=`
  `graphical-session.target` stop the game at logout and shutdown. At shutdown
  this happens while the compositor is still there. At logout niri has already
  exited, so the pinned client hangs and is killed after 5 s; without `PartOf=`
  it stayed running with no window.
- Checked in a VM with the real niri 26.04 (nested, winit): 25 of 25
  `niri msg action spawn` launches of a stand-in ended in their own scope, and
  the wrapper found niri still moving it in each traced launch. The pinned
  client opened a window from its own scope.
- niri puts what it spawns into `app-niri-*.scope` while the program already
  runs, and keeps a fork of itself as the parent until that is done. The
  wrapper waits for that parent to go before it takes its own scope, or niri
  can pull it back.
- A stop that arrives while the client is still loading is only handled once it
  has loaded; if that takes over 5 s, it is killed.
- Measured before → after, three runs each: pinned client with its display
  gone 90.2 s → 5.2 s, the same client with its display 0.2 s → 0.2 s, a whole
  VM shutdown with a SIGTERM-ignoring stand-in 91 s → 6 s.
- Without a user manager the game starts directly, without the limit.
- A core dump of this client is about 1 GB. Set `ulimit -c 0` when testing it.
