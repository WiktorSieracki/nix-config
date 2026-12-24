#!/usr/bin/env bash
# Is this image the one already published? Reads `gh release view latest --json
# assets,body` on stdin; the notes carry the store path (publish-iso.sh).
# usage: iso-unchanged.sh <store-path>
set -euo pipefail
jq -e --arg path "$1" '
  (.body | split("\n") | any(. == "Image: `" + $path + "`"))
  and (["nixos.iso", "checksums.txt"] - [.assets[].name] == [])
' >/dev/null
