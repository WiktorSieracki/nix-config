#!/usr/bin/env bash
# Keeps one open issue while something is broken: opened by the first failure,
# commented on by the next ones, closed by a green run.
# usage: update-issue.sh <success|failure> <markdown-file> [<title> <label>...]
# Without a title it is the issue of the weekly flake.lock update.
set -euo pipefail
result=$1 body=$2
title=${3:-The weekly flake.lock update is failing}
labels=("${@:4}")
if [ "$#" -lt 3 ]; then labels=(bug dependencies); fi

# Not `gh issue list --app github-actions`: it finds nothing. The oldest one, so
# that all runs agree on which it is.
number=$(gh api "repos/$GITHUB_REPOSITORY/issues?state=open&creator=github-actions%5Bbot%5D&direction=asc&per_page=100" \
  --jq "map(select(.title == \"$title\")) | .[0].number // empty")

case "$result" in
  success)
    if [ -n "$number" ]; then
      gh issue close "$number" --repo "$GITHUB_REPOSITORY" --comment "$(cat "$body")"
    fi ;;
  *)
    if [ -n "$number" ]; then
      gh issue comment "$number" --repo "$GITHUB_REPOSITORY" --body-file "$body"
    else
      gh issue create --repo "$GITHUB_REPOSITORY" --title "$title" "${labels[@]/#/--label=}" --body-file "$body"
    fi ;;
esac
