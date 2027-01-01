# feature notes: doctor

*Last updated: 2027-01-01*

## Why our own script (2027-01-01)

The idea is [`t3os-doctor`](https://github.com/pingdotgg/t3os/blob/719de94f7dba52f1220266313732c5facbaf1d67/bin/t3os-doctor).
Packaged as it is, most of its findings are wrong here: it expects Bash as the
login shell, a machine that never sleeps and its own agent screens.

## Thresholds

| Check | Warning | Failure |
| --- | --- | --- |
| disk `/` and `/boot` | from 80 % | from 90 % |
| tailnet key | under 30 days | under 14 days, or not connected |
| failed system or user unit | | always |
| version behind `main` or dirty | always | |
| restart | new kernel, initrd or kernel modules | |
| OOM kill | in the last 30 days | |
| worktree | no commit for 30 days, and as old itself | |
| development server without a parent | older than a day | |

Only a failure sets exit code 1. A "note" is a check that could not run. An
offline host is neither.

"Restart" does not compare the system paths: those differ after every switch.

## Limits

- The checked host needs `python3` on its `PATH`; the probe is sent to it over
  ssh. A host without it is reported, the `python` feature brings it.
- OOM kills need an account that may read the system journal (`wheel`), and
  reach back only as far as the journal does.
- "Commits behind" are counted in `~/.config/nix-config` of the machine that
  runs `doctor`, without fetching. An old clone gives two commits, no number.
- Worktrees: those in `~/.t3/worktrees` and the others of the same
  repositories. "Pushed" means what the last fetch knew, and a squash-merged
  branch whose remote branch is gone counts as unpushed. Both err towards
  keeping. No sizes: `du` over `node_modules` takes too long.
- `git worktree remove` also deletes ignored files without asking. A worktree
  with an ignored `.env*` file is therefore reported without a command.
- The VPS has no ssh access to the other machines, so there it checks itself.
