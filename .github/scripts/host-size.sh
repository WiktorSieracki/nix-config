#!/usr/bin/env bash
# Prints a Markdown summary of a host's size report (checks.system-<host>):
# the total, the change against the report in $2 when there is one, and what
# grew or shrank the most. Report lines are `<bytes> <name>`.
set -euo pipefail

awk -v old="${2:-}" '
  function gib(b) { return sprintf("%.1f GiB", b / 2^30) }
  function mib(b) { return sprintf("%+.0f MiB", b / 2^20) }
  # A version bump is one program that changed size, not one gone and one new.
  function program(name) { sub(/-[0-9].*$/, "", name); return name }
  { size = $1; sub(/^[0-9]+[ \t]+/, "") }
  FILENAME == old { before += size; diff[program($0)] -= size; next }
  { after += size; diff[program($0)] += size }
  END {
    if (!before) { print "**" gib(after) "** (nothing to compare with)"; exit }
    print "**" gib(after) "**, " mib(after - before) " against the target branch"
    for (p in diff) if (diff[p] >= 2^20 * 5 || diff[p] <= -2^20 * 5) printf "- %s: %s\n", p, mib(diff[p]) | "sort -t: -k1,1"
  }' ${2:+"$2"} "$1"
