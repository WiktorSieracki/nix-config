# feature notes: plasma

*Last updated: 2026-12-24*

## How to use it

Add `plasma` to `system` in a host's `features.json`. Next to `niri` both
sessions show up at the login screen (bottom left with the Breeze greeter) and
niri stays the default; without `niri` Plasma is the only one. For a machine
with Plasma only, list the features of `@base-desktop` and `@workstation` you
want one by one: both bundles contain features that need niri.

It costs about 640 MiB of download and 2.3 GiB on disk.

## Tried in a VM on 2026-12-24

- Plasma only: no niri or noctalia in the system; Firefox, VS Code, T3 Code and
  Discord opened from their launcher entries, LocalSend started by itself,
  `Meta+Return` opened Ghostty and `Meta+C` the main agent.
- Both sessions: niri, Plasma, niri, Plasma, each chosen at the login screen.

The live sandbox (`nix run .#sandbox`) cannot show Plasma: its runner waits for
niri and its store overlay is too small for the copy. The trial booted a
sandbox host with these features directly.

## Gotcha: a shortcut's command is a desktop entry's Exec line (2026-12-24)

**Symptom**: `sh -c '… $HOME …'` as `hotkeys.commands.<name>.command` failed the
build with a desktop entry validation error.
**Cause**: plasma-manager writes the commands to a `.desktop` file; `$` and
single quotes are reserved there.
**Fix**: put anything but a plain command in a `writeShellScript`.

## xdg-desktop-portal-gtk crashes at login (2026-12-24)

At the start of a Plasma session `xdg-desktop-portal-gtk` may end with SIGSEGV,
and with a niri session before it the unit stays `failed`. It starts again when
an application asks for it; Plasma itself uses `xdg-desktop-portal-kde`. Seen in
the VM only, cause not looked into.
