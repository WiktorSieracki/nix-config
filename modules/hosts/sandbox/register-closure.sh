# Runs inside the guest, as root: `sandbox deploy` sends it over ssh.
# Makes a closure from the shared host store valid in the guest's Nix DB
# without copying it. Any failure leaves the DB untouched.
#
# stdin: the closure's paths, one per line, an empty line, then the output of
# `nix-store --dump-db` for the same paths.
set -euo pipefail

# The variables exist for checks.sandbox-register; the runner sets neither.
upper="${SANDBOX_STORE_UPPER:-/nix/.rw-store/upper}"
drop_caches="${SANDBOX_DROP_CACHES:-/proc/sys/vm/drop_caches}"

paths=()
while IFS= read -r path && [ -n "$path" ]; do paths+=("$path"); done

# --load-db does not look at the disk. Without this test, a store that is not
# shared would get a DB full of paths that do not exist. -L: a store path may
# itself be a link to a file that only exists on a real machine.
all_visible() {
  for path in "${paths[@]}"; do
    [ -e "$path" ] || [ -L "$path" ] || return 1
  done
}

# The share is mounted with cache=always, so a path the guest looked up before
# the host built it stays "missing" until its cached lookup is dropped. Only
# then: the drop makes the guest look up the whole store again, which costs a
# small deploy more than it saves.
if ! all_visible; then
  echo 2 > "$drop_caches"
  if ! all_visible; then
    echo "register-closure: the guest cannot see $path" >&2
    exit 1
  fi
fi

# An interrupted copy leaves a partial path in the writable layer, on top of
# the host's good one. Only the copy can repair that.
for path in "${paths[@]}"; do
  if [ -e "$upper/${path##*/}" ] \
    && ! nix-store --check-validity "$path" </dev/null 2>/dev/null; then
    echo "register-closure: a partial copy hides $path" >&2
    exit 1
  fi
done

nix-store --load-db
