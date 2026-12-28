# feature notes: custom-scripts

*Last updated: 2026-12-28*

## Gotcha: do NOT move custom-scripts.nix — it uses builtins.readFile ./...

**Symptom**: moving `custom-scripts.nix` into a separate subfolder breaks the
feature build with a "file not found" error.
**Cause**: the module uses `builtins.readFile ./gitHttpsToSsh.sh` etc. — the
paths are relative to the `.nix` file's location. The `.sh` scripts must sit
next to it.
**Fix**: keep `custom-scripts.nix` + `*.sh` in one folder,
`modules/features/custom-scripts/`. An exception to the folder-per-feature rule.

## 2026-12-25: `pull` fetches ahead

- **Shape**: up to 20 repositories are fetched early, in the background; the loop
  is still serial and only merges what is there. Whatever goes wrong early is
  dropped, and `git pull` runs as it always did. Keep it that way: a first
  version pulled everything in parallel jobs and needed 200 more lines for
  prompts, signals and ssh limits.
- **Only https, GitHub and GitLab.com**: 16 logins at once made a real OpenSSH
  server drop connections (`MaxStartups 10:30:100`) and, with a passphrase, lock
  the client out before the question was shown (`PerSourcePenalties`).
- **No progress meter** on a terminal for a repository that was fetched early.

## 2026-12-28 (#92): `pull` updates the default branch, not the checkout

- The loop now fetches everything (`git fetch --prune origin`) and then moves
  only the default branch, so `git pull` is gone from it. The early fetches and
  their limits above are unchanged.
- **Another branch checked out**: main moves with a fetch from the repository
  into itself. `update-ref` would be shorter, but it also moves a branch that
  another worktree has checked out, and that worktree then shows everything as
  modified. The fetch refuses, and the repository is reported as failed.
- **`origin/HEAD`** is set by `git clone`, and by any fetch since git 2.48. Only
  a renamed default branch needs one more connection (`remote set-head --auto`).
