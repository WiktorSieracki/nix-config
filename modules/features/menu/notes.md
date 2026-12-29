# feature notes: menu

*Last updated: 2026-12-24*

`Mod+Shift+Space` opens one list of everything: actions of the enabled features,
apps, and features that are off ("Install"). Type to filter, `Ctrl+J`/`Ctrl+K` or
the arrows to move, Enter to run, Esc or the same shortcut to close. Plain `j`
and `k` go into the filter.

## Adding an entry

`flake.menuEntries.<feature>` next to the feature's code, see `menu.nix`. What
works in one session only gets `desktop = "niri"` or `"KDE"`. An entry that
changes the system has to ask first; `nix/roll-back.sh` is the example.

## Decisions (2026-12-24)

- **A window of our own, not noctalia's launcher**, because it has to work under
  Plasma too. noctalia v5 (#87) does not change that.
- **"Try once" builds the feature's package from its live sandbox machine**
  (`sandbox-<feature>`), so it is the version of this repo. Its settings are not
  applied. Took 11 seconds for `pi`, most of it evaluation.
- Apps are read from their desktop entries when the menu opens. With 48 apps the
  list takes 13 ms, the window about 0.1 s in the sandbox.

## Tried in a VM (2026-12-24)

niri: the shortcut, "shot" + Enter starts the screenshot, an app, the choice
behind Install. Plasma: the shortcut, "shot" + Enter starts Spectacle, "shut" +
Enter opens the log-out screen. On the desktop, without switching: roll back
names versions 92 and 91, and "n" changes nothing.
