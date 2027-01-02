# todoist — feature notes

2026-10-05: Added the feature — desktop app + CLI in one unit.

Two packages, one feature:

- `todoist-electron` — the official desktop app, repackaged from an AppImage
  (unfree). nixpkgs patches out the autoupdater, so it never tries to replace
  its own store path.
- `todoist` — the `sachaos/todoist` Go CLI, free.

`todoist-electron`'s own wrapper only passes `--ozone-platform-hint=auto` when
*both* `NIXOS_OZONE_WL` and `WAYLAND_DISPLAY` are set, and this config does not
set `NIXOS_OZONE_WL` globally. Hence the `symlinkJoin` wrapper that bakes it in
— the same workaround `discord` needs, and the reason the feature test greps for
the variable.

The CLI stores its API token in `~/.config/todoist/config.json` and prompts for
it on the first command that talks to the API (`todoist sync`). The token is not
managed by SOPS — nothing in this config writes that file, so the first run is
interactive. `todoist --help` works without it, which is what the feature test
asserts.

Keybind: `Mod+T` opens the app. It was previously `teams-for-linux`'s bind;
teams moved to `Mod+M` when this feature landed, because `flake.niriBinds` is
folded globally (every feature's binds reach niri's config whether or not a host
enables the feature), so two features claiming one chord resolve by attribute
order instead of by what is installed.

## 2026-10-16 — noctalia bar plugin + official CLI

Replaced the noctalia bar's local "Todo List" plugin (`plugin:todo`, a JSON
list on this machine only) with `plugin:todoist`, a plugin written here
(`noctalia-plugin/`) that reads and writes Todoist itself. Ticking a task on
the desktop completes it in Todoist, and the phone picks it up on its next
sync.

**CLI swap.** `sachaos/todoist` (`todoist`) is gone; the feature now ships
Doist's official `todoist-cli` (`td`). It has `--json` on every read
(`today`, `upcoming`, `inbox`), `task complete/uncomplete id:…`, and
natural-language `add`, which is everything the plugin needs. It reads
`TODOIST_API_TOKEN` or a token stored by `td auth login` (OAuth in the browser,
stored in the system keyring by default). The plugin's "Log in with Todoist"
button just runs `td auth login`. The token is not in SOPS. Without one, every
command exits 1 with `No API token found`, which the plugin (and the feature
test) key on.

**Plugin layout.** `todoist.js` is the logic: parsing, grouping, due labels,
error classification. It has no Qt imports, so `todoist.test.mjs` runs it under
node in the derivation's `checkPhase`, together with a `qmlformat` parse of
every QML file. A broken plugin fails the build instead of silently dropping
out of the bar. `Main.qml` owns state and spawns `td`. `BarWidget.qml` and
`Panel.qml` only bind to it. `td` and the app are substituted in as store paths
(`@td@`, `@todoistApp@`), because noctalia's PATH is whatever niri started with.

**Install path.** The noctalia wrapper's `preInstalledPlugins` would move
`NOCTALIA_CONFIG_DIR` into the read-only store, which breaks the runtime-
installed plugins (tailscale, mini-docker, …) and every plugin's settings.json.
So home-manager links the files one by one into
`~/.config/noctalia/plugins/todoist/` (`recursive = true`, so the directory is
real and writable). An activation step merges `states.todoist.enabled = true`
into `~/.config/noctalia/plugins.json`. noctalia ignores discovered plugins
that are not enabled there, and that file is runtime state it rewrites itself.

**After a rebuild** noctalia must be restarted to see the plugin or the new bar
slot: plugin discovery runs only at startup, and the bar layout comes from the
per-generation `NOCTALIA_SETTINGS_FILE` the running instance was launched with.

**The `todo` agent skill** moved here from `local-skills`. It now drives `td`
instead of `noctalia-ipc call plugin:todo`, and ships with the CLI it calls.

## 2026-10-17 — `todo` skill catches deferrals; evals in `todo-evals/`

The skill now also fires when the user defers work mid-conversation
("zróbmy to później", "odłóżmy to na potem") without saying "todo", and saves
the item with enough context to act on weeks later: a verb-first title plus a
description of what was decided, the repo, the branch and the files.

**`td add` takes no field options.** Quick add parses date, `p1`–`p4`,
`#Project` and `@label` out of the text, but `--description`, `--due` and
`--project` exist only on `td task add`, which stores the title verbatim. The
first version of the skill told agents to use `td add --description`, and every
such call failed with `unknown option '--description'`.

**Frontmatter is YAML.** The new description contains `"todo: …"`. In a plain
scalar that `: ` is a parse error, and Claude Code then loads the skill with no
description, so it silently stops triggering. The description is now a `>-`
block scalar, and `agentSkillsLib.testModules` adds a `check-skill-frontmatter`
assertion to every skill feature's test.

**Evals.** `todo-evals/harness.py` runs each query through a fresh `claude -p`
with the real config. The whole skill listing competes, the way it does in a
session. The `td` and `gh` binaries are stubbed, and a fake `TODOIST_API_TOKEN`
makes the real `td` fail with 401 if a stub is ever bypassed.
`--permission-mode default` is needed because the user default is
`bypassPermissions`. `Skill` must be in `--allowedTools`, or `-p` refuses to
load the skill at all.

Results, 3 runs per query (`triggers.json`) or 2 per scenario (`behavior.json`):

| | before | after |
|---|---|---|
| triggers, 10 should + 10 near-miss shouldn't | 18/20 | 20/20 |
| "X zróbmy później, teraz Y" fires | 0/3 | 3/3 |
| "przypomnij mi jak…" falsely fires | 2/3 | 0/3 |
| deferrals saved without asking first | 7/8 | 8/8 |
| saved items with repo + files in the description | 0/8 | 6/6 work items |
| `td` calls failing with an unknown option | 3 of 3 with a description | 0 |

The evals cost real model calls, so they are not part of `nix flake check`.
Re-run them after editing the description.

## 2026-10-17 — task descriptions in the panel

A task with a description shows its first line, greyed and cut to fit, under
the title. A chevron means there is more. Clicking the row unfolds the whole
description, wrapped, and a second click folds it back. `descriptionLines` in
`todoist.js` does the shaping (node-tested): Todoist descriptions are markdown,
so headings and quotes lose their markers, list and checklist items become
"• ", inline markup goes through `plainText`, and blank lines are dropped.

The set of unfolded ids lives on the panel, not in the row delegate, because
every refresh gives the ListView a new rows array and rebuilds every row. It
resets when the panel closes.

To screenshot an unfolded row, open the panel over IPC and click with `wlrctl`.
Don't "home" the pointer with `wlrctl pointer move -10000 -10000`: it lands in
niri's top-left hot corner, which opens the overview and closes the panel.

## 2026-11-03 — `td` and the `todo` skill moved to `todoist-cli`

Both now ship in the `todoist-cli` feature (with `todo/` and `todo-evals/`), so
the headless VPS can have them without the desktop app. This feature requires
it; the bar plugin still bakes in its own `td` store path. The entries above
about the skill and its evals refer to files now under
`../../todoist-cli/`.

## 2026-11-04 — newest first, selectable text, editing

The Inbox shows `childOrder` highest first, which is Todoist's own order upside
down. A new task gets max+1 from any client (panel, agent, phone), so it lands on
top without the panel writing anything, and a move is stored in Todoist itself.
The cost: the phone and the app show the same list the other way round. Today and
Upcoming still sort by date; inside equal day and priority, `addedAt` (printed only
with `--full`) puts the newest first.

A move starts on the grip left of the checkbox, because pressing the row's text
has to select it. It is Inbox-only: Today and Upcoming have no manual order of
their own here, and the grip hides if a task has a parent or section, whose
`childOrder` is counted separately.

`td task update --order N` writes the raw value: it doesn't shift other tasks, it
allows ties, and it refuses negatives. So `reorderPlan` computes the writes,
walking up from the bottom. The moved task takes the lowest free value and tasks
above it are pushed up only when there is no gap. Usually that is one write. The
move shows at once, and Inbox fetches landing during the writes are dropped, or
they would show it half applied.

Titles and unfolded descriptions are `TextEdit`s, so they can be selected with
the mouse and copied with Ctrl+C. A `TextEdit` can't elide, so long titles wrap.
Its `containmentMask` limits it to the text, so a click on the empty part of a
row still folds the description. Limiting it with `Layout.maximumWidth` instead
caps the whole `ColumnLayout`, which pushes short titles off the left edge. The
mask's function needs the typed signature `contains(point: point): bool`, or Qt
ignores it with a warning. The description preview stays an `NText`: it needs to
elide, and clicking it unfolds the row.

A refetch that changes nothing no longer replaces the tasks array. It used to
rebuild every row each minute, which would drop a selection and the scroll
position. The editor takes the place of the list rather than living in a row, so
it survives a rebuild too.

**`td task update` quirks.** It silently drops an empty `--description`, and the
API rejects one sent alone, so clearing a description needs `--stdin`. Quickshell
leaves the child's stdin pipe open when `stdinEnabled` is false from the start,
so `--stdin` hung forever. `runTd` starts with it enabled and then disables it,
which closes the pipe. Values use `--content=…`, so a leading dash stays text.

**Esc in the editor.** noctalia's window-wide Esc `Shortcut` closes the panel
before `Keys` sees the key, unless the item accepts it in
`Keys.onShortcutOverride`.

**Driving the panel without touching the real session.** Run a second noctalia
in `WLR_BACKENDS=headless WLR_RENDERER=pixman sway`, with `NOCTALIA_CONFIG_DIR`
pointing at a copy of the config. Copying the plugin sources there, with the
placeholders filled in, skips the system rebuild. `swaymsg seat cursor` does
nothing because the seat has no pointer, and `wlrctl` can't hold a button, so
drags need a small `zwlr_virtual_pointer_v1` client. Each `wtype` call creates a
new keyboard and focus is lost when it exits, so send one sequence per call; its
first keystrokes can also get lost, which is the tool and not the plugin.

## 2026-12-25 — adds and edits show at once

An edit is patched into the shown task right away and rolled back, with the
editor reopened, if `td` fails. A new task gets a provisional "Adding…" row in the
Inbox with the text as typed, because only the server can parse dates and labels;
the JSON `td add` prints then replaces it (it has no `childOrder` or `addedAt`,
which only `--full` reads carry). Text with a `#project` gets no such row, as the
task may not land in the Inbox. A fetch that overlaps a write is dropped and
repeated, or the old state would flash back. `td` calls are killed after 30 s; a
write that timed out may still have reached Todoist, and its error says so. The
text of a failed add or edit waits in `Main.qml` (in memory, so until noctalia
restarts) and the panel offers it again when the field or editor is free.

## 2027-01-01 — the app no longer dies with the process that started it

nixpkgs runs the app in bwrap with `--die-with-parent`; started directly by niri
it was gone after about 3 s. The package now sets `dieWithParent = false`. Cause
and the check for other programs: `../discord/notes.md` (2027-01-01).
