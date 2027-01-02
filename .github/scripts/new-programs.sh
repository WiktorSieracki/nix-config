#!/usr/bin/env bash
# Prints what a host gets that it did not have before, one line each: programs in
# another version, new downloads, newly installed programs. No output means that
# only the configuration changed.
# usage: new-programs.sh <old .drv> <new .drv>   (both in the local store)
set -euo pipefail

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

names() { sed -E 's|^.*/[a-z0-9]{32}-||; s|\.drv$||' | sort -u; }

# What ends up in a PATH: the inputs of the system's and of every account's
# environment. Our own scripts have no version, here they show up by name.
installed() {
  { grep -E -- '-(system-path|home-manager-path)\.drv$' "$1" || true; } |
    xargs -r nix-store --query --references | { grep '\.drv$' || true; } | names
}

for side in old new; do
  nix-store --query --requisites "$1" | { grep '\.drv$' || true; } | sort >"$tmp/$side"
  test -s "$tmp/$side"
  names <"$tmp/$side" >"$tmp/$side.names"
  installed "$tmp/$side" >"$tmp/$side.installed"
  shift
done

# Everything a recipe depends on is part of its hash, so a changed setting gives
# hundreds of new recipes under old names. New is a *name* with a version in it,
# or a download: that one has a fixed hash, which only changes with its content.
comm -13 "$tmp/old" "$tmp/new" | xargs -r nix derivation show >"$tmp/recipes"
{
  comm -13 "$tmp/old.installed" "$tmp/new.installed" | sed 's/$/ (installed)/'
  # Format 4 of `nix derivation show` nests the recipes, older ones do not.
  jq -r --rawfile old "$tmp/old.names" '
    ($old | split("\n") | map({(.): true}) | add) as $old
    | (.derivations // .)[]
    | (.structuredAttrs // .env // {}) as $attrs
    | if any(.outputs[]; has("hash")) then "\(.name) (download)"
      elif $attrs.pname and $attrs.version and ($old[.name] | not) then .name
      else empty end' "$tmp/recipes"
} | sort -u
