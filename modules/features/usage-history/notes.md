# feature notes: usage-history

*Last updated: 2027-01-01*

`usage-history` prints what has run strangely long, started slowly, used too
much, failed, or not been used for a long time. `--json` prints all of it, with
the limits it applied. It changes nothing.

## Privacy

The repo is public, the data is not. **Never put output of this command into an
issue, a commit, a pull request or a log of CI.** An agent that runs it sends the
output to the provider of its model; the command itself sends nothing. (`doctor`,
which it asks for the present state, looks up the newest commit on GitHub.)

- Stored: names of services, names of programs, times, CPU time, memory. In
  `/var/lib/usage-history/history.db`, for root and `wheel`.
- A program has a name only when it is installed or its file lies in the Nix
  store. Everything else is `(other)`, also in the list of crashes.
- Instances are cut off (`backup@home-me.service` → `backup@`), as they may hold
  a path. The name of a service somebody made by hand is kept.
- Never read: command lines, environments, window titles. What `doctor` finds
  about development servers and worktrees is left out, as it quotes those; run
  `doctor` itself for it.
- Accounts are not told apart, so the work account's programs are in there too.
- Hourly numbers for 14 days, daily ones, last uses and run times for 180 days.
  Deleted rows are overwritten (`secure_delete`).
- To delete everything: `sudo rm /var/lib/usage-history/history.db`.

## Why no ready-made tool (2027-01-01)

- **below** 0.11.0 stores every command line, and its
  [config](https://github.com/facebookincubator/below/blob/main/below/config/src/lib.rs)
  has no switch for it. It did not build in nixpkgs either.
- **atop** 2.13.0 stores command lines too: 429 lines with options in a one-minute
  log of the desktop.
- **ActivityWatch** is made for window titles and addresses, and knows nothing
  about CPU or memory.
- **Access times** of `/nix/store` never change, it is mounted read-only.

What is left is in the kernel and systemd already: process accounting
([acct(5)](https://man7.org/linux/man-pages/man5/acct.5.html), no arguments in
it), cgroup counters, and the journal. Starts, failures and crashes are read from
the journal when asked and not stored again.

## Cost, measured on the desktop (2027-01-01)

| What | Cost |
| --- | --- |
| one sample, every 5 minutes | 0.07 s of CPU time (0.02 % of one thread), 20 MB for 0.1 s |
| accounting, per process started | 0.005 ms of 0.95 ms, within the noise |
| between samples | no process; at most 16 MB of RAM for the kernel's records |
| database | grows to about 8 MB (simulated: 200 days of 16 hours, 200 names an hour) |
| the report | 0.6 s, 1.1 s with a full history |

## What it does not know

- **"Used" means "ran"**, also when an agent, a service or autostart started it.
  LocalSend starts at login, so it never counts as unused.
- **Not used** needs 30 days on which the computer was on. New packages start
  their own 30 days. Only packages a feature brings are listed; what a NixOS
  module pulls in cannot be removed by itself. On-demand programs are left out,
  they take no space.
- An Electron app counts under its own name only when the launcher, autostart or
  a service started it. From a terminal it is `electron`.
- Names have 15 letters in the kernel's records. Programs that share them are
  one (`xdg-desktop-por…`).
- Programs inside containers and Nix builds are left out; their service is
  counted as a whole.
- The last minutes of a service that ended between two samples are missing in its
  CPU time. Its programs are complete.
- Ages of processes include the time the computer slept.
- The report shows user services of the account that asks. Another account's
  processes are missing under "running strangely long" unless root asks.

## Gotcha: accounting must be turned on outside the sandbox (2027-01-01)

The kernel ties accounting to the mount the file is on. Turned on by the
sandboxed collector it would end together with the collector's private mounts.
Hence the separate `usage-history-accounting.service`. The file lies on a tmpfs of
its own: the kernel stops writing when that is 98 % full, and goes on when the
collector has emptied it.

## Later

The weekly report by an agent is #209. When `notify` is turned on (#102), it also
reports a failing collector, like any other failed service; `doctor` does now.
