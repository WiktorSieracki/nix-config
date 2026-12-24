# feature notes: crash-report

*Last updated: 2026-12-24*

## Using it

- Muted programs stand one per line in `~/.local/state/crash-report/muted`.
  Delete a line to hear about that program again.
- "Find out why" starts a T3 Code thread in `~/.config/nix-config`. Without the
  `t3` command, or when its server does not answer, the main agent opens in a
  terminal instead.
- Noctalia hides the notification after 15 seconds; it stays in the history.

## What raises no notification

- Processes started by an agent in T3 Code (cgroup `app-t3code-agents.slice`).
  Agents test unfinished things: 21 of the 30 crashes recorded on the desktop
  by 2026-12-24 came from there, all of Todoist's and Spotify's among them.
- Other accounts and system services.

An app that runs on the shared Electron package is called "electron" here; the
journal does not say which one it was.

## What the agent gets

Program, feature, signal, time, PID and the stack trace from the journal. Not
the core dump, and not the command line or environment: both can hold tokens.
The skill tells the agent to stay away from the dump as well.

## Gotcha: the live sandbox installs the test's stand-ins (2026-12-24)

The sandbox adds a feature test's `extraHmModules`, so `notify-send` there is
the test's script and no notification shows. Override `PATH` of
`crash-report.service` with a drop-in in the guest to try the real one. Tried
that way on 2026-12-24: notification, both buttons (real clicks), silence after
muting and a restart.
