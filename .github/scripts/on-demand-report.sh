#!/usr/bin/env bash
# Prints one Markdown line per program a host downloads on first start: how big
# the download is, and what no cache has and the user's computer has to build.
# Reads `nix build --dry-run` output from the files named <program> in $1.
set -euo pipefail

for file in "$1"/*; do
  [ -e "$file" ] || exit 0
  size=$(sed -nE 's/.*paths? will be fetched \((.*)\):$/\1/p' "$file")
  # Only the derivations listed under "will be built", without hash and suffix.
  built=$(awk '/will be built:/ {on = 1; next} /^[^ ]/ {on = 0} on' "$file" |
    sed -E 's|^ *//?nix/store/[a-z0-9]{32}-(.*)\.drv$|\1|' | paste -sd ' ' -)
  echo "- **$(basename "$file")**: ${size:-nothing to download}; built locally: ${built:-nothing}"
done
