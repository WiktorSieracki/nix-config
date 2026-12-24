# Upload the programs we compile ourselves to the personal Cachix cache.
# Usage: cache-push [store-path...]   (extra paths to upload, e.g. test results)
#
# What qualifies is decided by `cachePackages` in modules/cache-packages.nix:
# our own builds with a free license. The cache is public, so unfree programs we
# repackage (Discord, Slack, ...) must not end up there. Used by CI as well.

CACHE_NAME=wiktor-nixos
TOKEN_FILE=/run/secrets/cachixAuthToken
FLAKE="${NH_FLAKE:-.}"

if [[ -z "${CACHIX_AUTH_TOKEN:-}" ]]; then
  if [[ ! -r "$TOKEN_FILE" ]]; then
    echo "cache-push: cannot read $TOKEN_FILE — add cachixAuthToken to secrets.yaml (sops secrets.yaml), then re-activate (nh os test)" >&2
    exit 1
  fi
  CACHIX_AUTH_TOKEN="$(<"$TOKEN_FILE")"
fi
if [[ "$CACHIX_AUTH_TOKEN" == "CHANGE_ME" ]]; then
  echo "cache-push: cachixAuthToken is still the CHANGE_ME placeholder — put your real token in secrets.yaml and re-activate" >&2
  exit 1
fi
export CACHIX_AUTH_TOKEN

own="$(
  nix eval --raw "$FLAKE#legacyPackages.x86_64-linux.cachePackages" \
    --apply 'ps: builtins.unsafeDiscardStringContext (builtins.concatStringsSep "\n" (map (p: p.outPath) (builtins.attrValues ps)))'
)"

paths=("$@")
while read -r path; do
  # Only what was built here: absent means not needed by this build, signed
  # means it came from a cache.
  if [[ -e "$path" ]] && nix path-info --json "$path" | jq -e 'all(.[]; (.signatures // []) | length == 0)' >/dev/null; then
    paths+=("$path")
  fi
done <<<"$own"

if [[ ${#paths[@]} -eq 0 ]]; then
  echo "cache-push: nothing to push — none of our own packages were built here"
  exit 0
fi

printf 'cache-push: %s\n' "${paths[@]}"
printf '%s\n' "${paths[@]}" | cachix push "$CACHE_NAME"
