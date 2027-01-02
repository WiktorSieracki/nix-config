#!/usr/bin/env bash
# Takes the host builds (system-<host>) that a pull request can do without out of
# the planned checks: those that get no new program and no new version. They are
# built on main after the merge.
#
# usage: defer-hosts.sh <head.jsonl> <base.jsonl> < checks.json
#   both files: output of nix-eval-jobs, for the pull request and its target branch
# Prints the remaining checks as a JSON array, and the reasons to the job summary.
# When in doubt (the target branch has no such host, or it does not evaluate),
# the host is built.
set -euo pipefail
head=$1 base=$2
dir=$(dirname "$0")
summary=${GITHUB_STEP_SUMMARY:-/dev/stderr}

drv() { jq -r --arg check "$2" 'select(.attr == $check) | .drvPath // empty' "$1"; }

checks=$(cat)
echo "### Host builds" >>"$summary"
while read -r check; do
  old=$(drv "$base" "$check")
  new=$(drv "$head" "$check")
  if [ -z "$old" ]; then
    echo "- **$check**: built, nothing to compare with" >>"$summary"
  elif ! programs=$(bash "$dir/new-programs.sh" "$old" "$new"); then
    echo "::warning::could not compare $check, building it" >&2
    echo "- **$check**: built, the comparison failed" >>"$summary"
  elif [ -n "$programs" ]; then
    count=$(wc -l <<<"$programs")
    some=$(head -n 10 <<<"$programs" | paste -sd, | sed 's/,/, /g')
    if [ "$count" -gt 10 ]; then some+=" and $((count - 10)) more"; fi
    echo "- **$check**: built, new: $some" >>"$summary"
  else
    echo "- **$check**: left for main, no new programs or versions" >>"$summary"
    checks=$(jq -c --arg check "$check" '. - [$check]' <<<"$checks")
  fi
done < <(jq -r '.[] | select(startswith("system-"))' <<<"$checks")
echo "$checks"
