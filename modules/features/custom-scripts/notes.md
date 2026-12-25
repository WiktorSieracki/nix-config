# feature notes: custom-scripts

*Last updated: 2026-12-25*

## Gotcha: do NOT move custom-scripts.nix — it uses builtins.readFile ./...

**Symptom**: moving `custom-scripts.nix` into a separate subfolder breaks the
feature build with a "file not found" error.
**Cause**: the module uses `builtins.readFile ./gitHttpsToSsh.sh` etc. — the
paths are relative to the `.nix` file's location. The `.sh` scripts must sit
next to it.
**Fix**: keep `custom-scripts.nix` + `*.sh` in one folder,
`modules/features/custom-scripts/`. An exception to the folder-per-feature rule.

## 2026-12-25: `pull` works on 16 repositories at once

- **Why 16, and 8 for an ordinary ssh server**: a default sshd drops connections
  at random once 10 are waiting to log in (`MaxStartups 10:30:100`), and since
  OpenSSH 9.8 it locks an address out for a while when logins break off
  (`PerSourcePenalties`). With 16 at once and a passphrase, a real sshd refused
  everything before the question was shown. So on such a server one job goes
  first, then 8. GitHub and GitLab.com run their own ssh servers and get all 16.
  A connection that is dropped anyway is tried again alone. `PULL_JOBS=1 pull`
  goes back to one at a time.
- **Prompts**: jobs have no terminal. Their askpass takes a note and refuses, and
  the repository is pulled again in the foreground, where git and ssh ask as
  usual. A hook that opens `/dev/tty` by itself finds none.
- **Not on a terminal any more**: git's progress meter is gone, because the
  output is held back until the repository's turn.
- **Order between repositories is gone**: if `a` has the neighbour `b` as its
  remote, `a` may fetch before or after `b` is updated.
