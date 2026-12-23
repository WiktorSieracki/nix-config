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
