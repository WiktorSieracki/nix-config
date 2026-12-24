#!/usr/bin/env bash
# Self-tests of the CI scripts; run by the `coverage` job.
set -euo pipefail
dir=$(dirname "$0")
script="$dir/uncached-checks.sh"

ok='{"attr":"feature-b","cacheStatus":"notBuilt"}
{"attr":"feature-a","cacheStatus":"notBuilt"}
{"attr":"lint","cacheStatus":"notBuilt"}
{"attr":"feature-c","cacheStatus":"cached"}
{"attr":"feature-d","cacheStatus":"local"}'

expect() { # description, expected, actual
  [ "$2" = "$3" ] || { echo "FAIL $1: expected $2, got $3" >&2; exit 1; }
  echo "ok   $1"
}

expect "lists what is not cached, sorted" '["feature-a","feature-b","lint"]' "$(bash "$script" <<<"$ok")"
expect "leaves out named checks" '["feature-a","feature-b"]' "$(bash "$script" lint formatting <<<"$ok")"
expect "everything cached" '[]' "$(bash "$script" <<<'{"attr":"x","cacheStatus":"cached"}')"
if bash "$script" <<<'{"attr":"feature-x","error":"boom"}' 2>/dev/null; then
  echo "FAIL an evaluation error must fail" >&2; exit 1
fi
echo "ok   an evaluation error fails"
if bash "$script" </dev/null 2>/dev/null; then
  echo "FAIL empty input must fail" >&2; exit 1
fi
echo "ok   empty input fails"

verdict() { # coverage, hosts, plan, test, checks
  if COVERAGE=$1 HOSTS=$2 PLAN=$3 TEST=$4 CHECKS=$5 bash "$dir/ci-verdict.sh" >/dev/null; then echo pass; else echo fail; fi
}
s=success
expect "all green" pass "$(verdict $s $s $s $s '["a"]')"
expect "nothing to run" pass "$(verdict $s $s $s skipped '[]')"
expect "tests skipped although planned" fail "$(verdict $s $s $s skipped '["a"]')"
expect "red coverage" fail "$(verdict failure $s $s $s '["a"]')"
expect "red host" fail "$(verdict $s failure $s $s '["a"]')"
expect "red plan" fail "$(verdict $s $s failure skipped '')"
expect "red test" fail "$(verdict $s $s $s failure '["a"]')"
expect "cancelled test" fail "$(verdict $s $s $s cancelled '["a"]')"

dry=$(mktemp -d)
trap 'rm -rf "$dry"' EXIT
hash=$(printf 'a%.0s' {1..32})
cat >"$dry/lmms" <<EOF
this derivation will be built:
  /nix/store/$hash-lmms-with-ladspa.drv
these 2 paths will be fetched (10.0 MiB download, 40.0 MiB unpacked):
  /nix/store/$hash-lmms-1.3
EOF
cat >"$dry/zed" <<EOF
this path will be fetched (1.0 MiB download, 4.0 MiB unpacked):
  /nix/store/$hash-zed
EOF
expect "on-demand report" "- **lmms**: 10.0 MiB download, 40.0 MiB unpacked; built locally: lmms-with-ladspa
- **zed**: 1.0 MiB download, 4.0 MiB unpacked; built locally: nothing" "$(bash "$dir/on-demand-report.sh" "$dry")"

printf '%s\n' '3221225472 zed-1.2' '1048576 small-1' >"$dry/new"
printf '%s\n' '1073741824 zed-1.1' '1073741824 blender-5' '1048576 small-1' >"$dry/old"
expect "host size without a base" "**3.0 GiB** (nothing to compare with)" "$(bash "$dir/host-size.sh" "$dry/new")"
expect "host size against a base" "**3.0 GiB**, +1024 MiB against the target branch
- blender: -1024 MiB
- zed: +2048 MiB" "$(bash "$dir/host-size.sh" "$dry/new" "$dry/old")"

unchanged() { # store path, release JSON
  if bash "$dir/iso-unchanged.sh" "$1" <<<"$2"; then echo same; else echo publish; fi
}
# shellcheck disable=SC2016 # Markdown backticks
release='{"body":"Commit: abc\nImage: `/nix/store/x-iso`\n","assets":[{"name":"nixos.iso"},{"name":"checksums.txt"}]}'
expect "same ISO" same "$(unchanged /nix/store/x-iso "$release")"
expect "another ISO" publish "$(unchanged /nix/store/y-iso "$release")"
expect "a path that only starts the same" publish "$(unchanged /nix/store/x "$release")"
expect "release without its file" publish "$(unchanged /nix/store/x-iso "${release/nixos.iso/nixos.iso.new}")"
expect "no release yet" publish "$(unchanged /nix/store/x-iso '{"body":"","assets":[]}')"

# A stand-in for GitHub: the release is a directory, an asset's id is its name.
mkdir "$dry/bin" "$dry/release"
cat >"$dry/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cd "$RELEASE"
last="${*: -1}"
case "$*" in
  "release view"*) ;;
  "release upload"*)
    [ -z "${FAIL_UPLOAD:-}" ] || exit 1
    for f in "$@"; do case "$f" in *.new) cp -L "$f" . ;; esac; done ;;
  "release edit"*) cp "$last" ../notes ;;
  "api -X DELETE"*) rm "$(basename "$last")" ;;
  "api -X PATCH"*) mv "$(basename "$4")" "${last#name=}" ;;
  "api "*) for f in *; do printf '%s\t%s\n' "$f" "$f"; done ;;
esac
EOF
chmod +x "$dry/bin/gh"
publish() {
  echo new >"$dry/image.iso"
  PATH="$dry/bin:$PATH" RELEASE="$dry/release" GITHUB_REPOSITORY=o/r \
    bash "$dir/publish-iso.sh" "$dry/image.iso" /nix/store/x-iso abc >/dev/null 2>&1
}
echo old >"$dry/release/nixos.iso"
echo old >"$dry/release/nixos.iso.part-aa"
if FAIL_UPLOAD=1 publish; then echo "FAIL a failed upload must fail" >&2; exit 1; fi
expect "a failed upload keeps the old ISO" old "$(cat "$dry/release/nixos.iso")"
publish
expect "publishing replaces everything" "checksums.txt nixos.iso" "$(cd "$dry/release" && echo *)"
expect "the new ISO is served" new "$(cat "$dry/release/nixos.iso")"
expect "its checksum matches" "nixos.iso: OK" "$(cd "$dry/release" && sha256sum -c checksums.txt)"
expect "the next run recognises it" same "$(unchanged /nix/store/x-iso \
  "$(jq -n --rawfile body "$dry/notes" '{body: $body, assets: [{name: "nixos.iso"}, {name: "checksums.txt"}]}')")"
