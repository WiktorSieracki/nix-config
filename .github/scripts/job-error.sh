#!/usr/bin/env bash
# Reads the log of a failed job on stdin and prints the one line that says why.
set -euo pipefail

# Without timestamps, colours and nix's "       > " in front of quoted log lines.
log=$(tr -d '\0' | sed -E 's/^\xEF\xBB\xBF//; s/^[0-9]{4}-[^ ]+Z //; s/\x1b\[[0-9;]*m//g; s/^ *(> )?//')

# Over the time limit: whatever else is in the log is not why it stopped.
line=$(sed -nE "s/^##\[error\](The action .* has timed out.*)/\1/p" <<<"$log" | tail -1)
# An evaluation error or a failed assertion: nix prints the cause last.
[ -n "$line" ] || line=$(grep -E '^([A-Za-z_.]*Error|error): .' <<<"$log" | grep -vE '^error: (Cannot build|Build failed)' | tail -1 || true)
# A failed build: nix prints the package that broke first, then what needed it.
if [ -z "$line" ]; then
  line=$(sed -nE "s|^error: (Cannot build) '/nix/store/[a-z0-9]{32}-(.*)\.drv'.*|\1 \2|p" <<<"$log" | sed -n 1p)
fi
echo "${line:-no error message in the log}"
