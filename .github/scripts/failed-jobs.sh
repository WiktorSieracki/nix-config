#!/usr/bin/env bash
# Prints one Markdown line per failed job of a workflow run, with the reason.
# `ci-ok` is left out: it only repeats the verdict of the others.
# usage: failed-jobs.sh <run-id>
set -euo pipefail
dir=$(dirname "$0")

# Newer versions of gh refuse to print a log with colours without the flag,
# older ones do not know the flag.
job_log() {
  local path="repos/$GITHUB_REPOSITORY/actions/jobs/$1/logs"
  gh api --allow-escape-sequences "$path" 2>/dev/null || gh api "$path"
}

gh api --paginate "repos/$GITHUB_REPOSITORY/actions/runs/$1/jobs?per_page=100" --jq '
  .jobs[] | select(.conclusion == "failure" or .conclusion == "timed_out")
  | select(.name != "ci-ok") | "\(.id)\t\(.name)"' |
  while IFS=$'\t' read -r id name; do
    # A runner that died leaves no log.
    reason=$(job_log "$id" </dev/null | bash "$dir/job-error.sh") || reason="no log"
    # In a code span, so that nothing in a log is read as Markdown or a mention.
    echo "- **$name**: \`$(tr -d '`' <<<"$reason" | cut -c1-300)\`"
  done
