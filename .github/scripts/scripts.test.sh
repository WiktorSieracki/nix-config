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
