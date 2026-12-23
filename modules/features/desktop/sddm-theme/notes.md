# sddm-theme — feature notes

## 2026-09-03 — split out of `desktop` as an opt-in toggle

(The theme itself was replaced on 2026-12-23, see below.)

The qylock "forest" greeter theme (video background) used to be hardwired into
the `desktop` feature. It is now its own feature so the greeter can be flipped
between native and themed by adding/removing `"sddm-theme"` from a host's
`features.json` `system` list. `desktop` alone gives the stock NixOS SDDM
greeter with no wallpaper (`services.displayManager.sddm.theme` left at its
default `""`).

## Cursor

The cursor override (`settings.Theme.CursorTheme`) stays in `desktop`, not here:
the NixOS module only supplies a cursor for the breeze theme, so *any* other
value — including the empty default — leaves the greeter pointer invisible.
It is a greeter-wide fix, not part of this skin.

## Greeter changes need a reboot

`display-manager.service` is not restarted by a `nixos-rebuild switch`, so
toggling this feature only shows up after a reboot (or an explicit
`systemctl restart display-manager`, which kills the running session).

## 2026-12-23 — own theme "forest-steps" instead of qylock's "forest"

qylock's theme brought its own video background, so it never matched the
desktop. `./theme` uses the wallpaper from the `wallpapers` feature instead and
needs no extra Qt modules.

Keys: type the password, Enter logs in, Up/Down switches account, Esc clears.
The session chooser only appears when more than one session is installed.

`desktopNixos` logs in automatically, so there the greeter only shows up after
logging out. `laptopNixos` has no autologin and shows it on every boot.

## Previewing without logging out

`sddm-greeter-qt6 --test-mode --theme <dir>` runs the theme in a window (or
inside a headless sway, for screenshots). Two traps:

- Test mode reports that the machine can't suspend, reboot or power off, so the
  power buttons are hidden there.
- QML errors go to the journal unless `QT_FORCE_STDERR_LOGGING=1` is set.
