#!/usr/bin/env bash
# The verdict of the `ci-ok` job: succeeds only when every job succeeded, or
# `test` was skipped because `plan` found nothing to run. Reads the job results
# from COVERAGE, HOSTS, PLAN, TEST and the planned checks from CHECKS.
set -euo pipefail

echo "coverage=$COVERAGE hosts=$HOSTS plan=$PLAN test=$TEST"
for result in "$COVERAGE" "$HOSTS" "$PLAN"; do
  if [ "$result" != success ]; then exit 1; fi
done
if [ "$TEST" = skipped ] && [ "$CHECKS" = '[]' ]; then exit 0; fi
[ "$TEST" = success ]
