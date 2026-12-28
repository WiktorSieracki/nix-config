#!/usr/bin/env bash
# Shortens the list from failed-jobs.sh to one line for a commit status, which
# holds 140 characters. A host that does not evaluate comes first: `plan` and the
# tests fail with it and say less.
set -euo pipefail

mapfile -t failed
if [ "${#failed[@]}" = 0 ]; then
  echo "Failed, see the run"
  exit 0
fi
more=""
if [ "${#failed[@]}" -gt 1 ]; then more=" (+$((${#failed[@]} - 1)) more)"; fi
# shellcheck disable=SC2016 # Markdown backticks
first=$(printf '%s\n' "${failed[@]}" | grep -m1 '^- \*\*host ' || echo "${failed[0]}")
line=$(sed -E 's/^- \*\*(.*)\*\*: `(.*)`$/\1: \2/' <<<"$first")
echo "${line:0:$((140 - ${#more}))}$more"
