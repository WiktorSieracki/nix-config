# Live sandbox — feature notes

Non-executable knowledge about the sandbox host itself. Reproducible facts belong
in `checks.sandbox-eval` or a feature's `check.sh`; this file holds what a test
cannot express.

## 2026-09-19 — virtiofs needs shared memory, or the guest never boots

**Symptom:** `sandbox up` builds fine, QEMU starts, the window appears — and
nothing else happens. No console, no ssh. The journal repeats
`vhost_set_vring_kick failed: Input/output error`, `Error starting vhost: 5`,
and virtiofsd logs `Waiting for daemon failed: HandleRequest(InvalidParam)`.

**Cause:** the guest gets `/nix/store` over virtiofs (`vhost-user-fs`), which
requires QEMU's guest RAM to be a shareable `memfd`. nixpkgs enables the
virtiofs *shares* by default (`mountHostNixStore`) but leaves
`virtualisation.qemu.enableSharedMemory` off (`mkEnableOption`, default false),
so the two halves disagree and the store never mounts.

**Fix:** `virtualisation.qemu.enableSharedMemory = true` in the sandbox host.

The `vm` host (`modules/hosts/vm/`) has the same gap — verified with
`nix eval .#nixosConfigurations.vm.config.virtualisation.vmVariant.virtualisation.qemu.enableSharedMemory`
→ `false`. Left alone for now; it is a one-line fix when someone touches it.

## 2026-09-19 — the deployable system and the bootable system must be one

**Symptom:** `sandbox deploy <f>` dies in eval with *"The ‘fileSystems’ option
does not specify your root file system"*, even though the same host boots.

**Cause:** with `virtualisation.vmVariant`, the root filesystem exists only in
the VM variant. `nixos-rebuild --target-host` builds plain
`config.system.build.toplevel`, which therefore has no root and cannot
evaluate — the machine boots but nothing can ever be installed into it.

**Fix:** import `virtualisation/qemu-vm.nix` directly instead of going through
`vmVariant`, so the host's own toplevel *is* the VM. `build-vm.nix` defines
`system.build.vm` with `mkDefault`, so importing qemu-vm overrides it cleanly.

## 2026-09-19 — a deploy that ends in grub-install

**Symptom:** `deploy` copies the whole closure, then fails at the last step:
`grub-install: error: will not proceed with blocklists` / `Failed to install
bootloader`, leaving the machine half-switched.

**Cause:** the `core` floor enables GRUB. The sandbox boots its kernel directly
(`-kernel`/`-initrd`) and has no ESP, so there is nothing to install into.

**Fix:** `boot.loader.grub.enable = lib.mkForce false` in the sandbox host.

## 2026-09-19 — ssh eats the quoting you thought you had

**Symptom:** `wait_for_session` timed out for two minutes while niri had in fact
been running the whole time.

**Cause:** ssh joins its arguments with spaces and hands the result to the remote
*shell*. `guest sh -c 'test -n "$NIRI_SOCKET" && niri msg version'` arrives
unquoted: `$NIRI_SOCKET` expands in the remote login shell (empty), and the
`&& …` half runs outside `sandbox-env` entirely. Every probe command was
affected, not just this one.

**Fix:** the runner re-quotes each argument with `printf '%q '`, so the remote
shell reconstructs exactly the words that were passed.

## 2026-09-19 — OPEN: the guest session has no seat, so it receives no input

**Symptom:** the agent can *look* but not *click*. niri renders, `niri msg`
works, `grim` works, but no synthetic input reaches the compositor: niri's
startup hotkey overlay stays on screen through every attempt, and `Super+O`
(overview) does nothing. Tried and rejected: `wtype` (exit 0, virtual-keyboard
protocol — reaches clients, never the compositor), `ydotool` (exit 0, with and
without the unit's `PrivateUsers`/`DevicePolicy` hardening), QMP `send-key`
(device-level injection, also no effect).

**Cause (diagnosed, not yet fixed):** the tester's graphical session is not on a
seat. In the guest:

```
loginctl list-seats            → seat0 (exists)
loginctl show-session 3        → Class=manager  Seat=  TTY=
/proc/<niri pid>/cgroup        → user@1000.service/session.slice/niri.service
ls -l /dev/input/event*        → root:input 660, no per-session ACL
```

There is no `Class=user Seat=seat0` session for the SDDM autologin at all, so
logind hands out no input-device ACLs and libseat's logind backend has no
session to take devices from. niri still renders because `tester` is in the
`video` group and can open `/dev/dri/card0` directly — which is exactly why the
failure looks like "input is broken" rather than "the session is wrong".

**Likely fix to try next:** give the sandbox a real seat0 session — getty
autologin on tty1 starting `niri-session` from the shell — instead of SDDM
autologin. Cheaper and closer to how a headless test VM should work, at the cost
of no longer exercising the greeter (which `sddm-theme` would want).

**Until then:** the sandbox verifies *what is on screen* and *what the
compositor reports*, plus anything reachable through `niri msg action` and
client-level typing. It cannot yet verify that a **keybind** is wired — only
that the action behind it works.

## 2026-12-19 — cua-driver's virtual pointer works around the missing seat (#69)

**Symptom → question:** with no seat (entry above), nothing could click inside
the guest. cua-driver drives niri through Wayland protocols, not input devices.
Would its pointer reach the compositor anyway?

**Result (tested live in `sandbox-fish`, gnome-calculator as the target):**

| Input | Route | Works? |
|---|---|---|
| `click` with `scope:"desktop"` | `wlr-virtual-pointer` → niri | **yes.** Clicks go through the compositor: the first one dismissed niri's hotkey overlay and focused the window, then 1 + 2 = gave 3, and the Basic ▾ popover opened. |
| `type_text`, foreground | virtual keyboard → focused client | **yes.** Read back over AT-SPI: `zażółć gęślą jaźń` came through exactly, 17 chars, NFC. The guest's font draws Polish diacritics detached (`zazółc´`), and `wtype` draws them the same way, so that is the font, not the input. |
| `hotkey ctrl+alt+a` (app shortcut) | virtual keyboard | **yes.** Calculator switched to Advanced. |
| `hotkey super+o` (niri bind, overview) | virtual keyboard | **no.** `niri msg overview-state` stays closed. Virtual-keyboard input is delivered to the focused client without passing niri's bind table. The first try even typed a plain `o` into the app. |
| `get_window_state` | AT-SPI | **yes**, once the a11y bus runs: a 38-element tree with tokens. A per-window screenshot is refused (`surface_identity_unproven`: niri 26.04 does not report where a tiled window is). Use `get_desktop_state`/`sandbox shot` and desktop-scope clicks instead. |
| any input before a window has focus | — | `delivery_mode:"foreground"` fails with "niri did not confirm focus" while the hotkey overlay is up, and background mode has no route on Wayland. A desktop-scope click is the way in. |

**Consequence:** the sandbox can now verify pointer flows, typing and app
shortcuts. It still cannot verify that a **niri keybind** is wired. That needs
real device input, which still waits on the seat fix above.

**Wiring:**
- `modules/hosts/sandbox/default.nix` adds the same wrapped build the
  `cua-driver` feature uses (`flake.cuaDriverPackage`), the AT-SPI bus, a
  system-dconf `toolkit-accessibility` default, and a `cua-driver serve` user
  service, so successive calls share one session and its element tokens.
- `sandbox cua <tool> [json]` calls it. It also runs `sandbox cua list-tools`
  and `sandbox cua describe <tool>`.

**Gotchas found on the way:**
- `org.a11y.Bus` is only D-Bus-*activatable* until something asks for it.
  cua-driver's AX check reports "not reachable" in that state, so the service
  `wants` `at-spi-dbus-bus.service`. Apps launched before the bus starts do
  not show up in the tree.
- `cua-driver call` does not start the daemon, and the socket appears about
  1 s after the unit is active. The runner starts the unit and waits for the
  socket.

## 2026-12-19 — OPEN: `deploy` restarts SDDM, but niri survives it

**Symptom:** after `sandbox deploy`, a user unit added by the new generation
stayed `inactive` even though it is `wantedBy = graphical-session.target`.

**Cause (observed):** `systemctl restart display-manager` restarts SDDM, which
logs in again: a new `Class=user Seat=seat0 TTY=tty1` session appears. But the
running niri (PID 973, started at boot) is `niri.service` in the user manager.
It is not a child of SDDM, so it keeps running and `graphical-session.target`
never goes down. So the runner's promise "the session comes back empty and
matches the new generation" does not hold: niri keeps the old generation's
config. New user units wanted by the target are not started.

**Workaround in place:** `sandbox cua` starts its unit explicitly.

**To fix properly:** make `deploy` restart the user session, e.g.
`systemctl --user -M tester@ stop graphical-session.target niri.service` before
restarting the display manager. Then check the new niri lands in the seat0
session. It may also fix the seat bug above.

## 2026-12-25 — `deploy` registers the closure instead of copying it

**Symptom:** `sandbox deploy t3code` always died with "No space left on
device", and `deploy vscode` spent half its time copying 1.15 GB.

**Cause:** the guest mounts the host's `/nix/store`, but its Nix DB only knows
the base system. `nixos-rebuild --target-host` asks the DB, so it copied paths
the guest could already read into the guest's 1.5 GB tmpfs.

**Fix:** the runner builds the toplevel, loads its registration into the guest's
DB (`register-closure.sh`), then runs `nixos-rebuild switch --store-path`. That
still calls `nix-copy-closure`: a 0.3 s no-op after a registration, the old full
copy when registering failed.

Whole deploy, median, main → now: menu 7.3 → 7.5 s, crash-report 10.1 → 8.2 s,
vscode 15.1 → 8.6 s, t3code fails → 8.4 s. The rest is the switch and the
session restart, which no copy trick can shorten.

**Gotchas:**
- The share is mounted with `cache=always`. A path the guest looked up *before*
  the host built it stays "No such file" until `echo 2 >
  /proc/sys/vm/drop_caches`. Doing that on every deploy made small ones
  slower, so the script does it only when a path is missing.
- The guest now runs the feature straight from the host's store, so a GC on the
  host must not take it: `deploy` keeps an out-link in the state dir. The base
  VM built by `up` has no such root, as before.
