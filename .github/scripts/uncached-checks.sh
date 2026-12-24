#!/usr/bin/env bash
# Reads the JSON lines of `nix-eval-jobs --check-cache-status` on stdin and
# prints the names of the checks that still have to run, as a JSON array.
#
# A check's derivation hash covers everything that can change its result, so
# "already in a binary cache" means "already passed with exactly these inputs".
# That is the whole affected-tests logic: no path filters to maintain.
#
# Arguments: names to leave out (checks another job already runs).
# Fails when any check does not evaluate, naming it.
set -euo pipefail

jobs=$(cat)

errors=$(jq -r 'select(.error) | "\(.attr): \(.error)"' <<<"$jobs")
if [ -n "$errors" ]; then
  echo "::error::checks that do not evaluate" >&2
  echo "$errors" >&2
  exit 1
fi
if [ -z "$jobs" ]; then
  echo "::error::no checks found" >&2
  exit 1
fi

jq -c -n --args '
  [inputs | select(.cacheStatus == "notBuilt") | .attr
    | select(. as $a | $ARGS.positional | index($a) | not)]
  | unique' "$@" <<<"$jobs"
