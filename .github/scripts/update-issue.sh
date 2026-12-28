#!/usr/bin/env bash
# Keeps one open issue while the weekly flake.lock update is broken: opened by
# the first failure, commented on by the next ones, closed by a green run.
# usage: update-issue.sh <success|failure> <markdown-file>
set -euo pipefail
result=$1 body=$2
title='The weekly flake.lock update is failing'

number=$(gh issue list --repo "$GITHUB_REPOSITORY" --state open --app github-actions --limit 100 \
  --json number,title --jq "map(select(.title == \"$title\")) | .[0].number // empty")

case "$result" in
  success)
    if [ -n "$number" ]; then
      gh issue close "$number" --repo "$GITHUB_REPOSITORY" --comment "$(cat "$body")"
    fi ;;
  *)
    if [ -n "$number" ]; then
      gh issue comment "$number" --repo "$GITHUB_REPOSITORY" --body-file "$body"
    else
      gh issue create --repo "$GITHUB_REPOSITORY" --title "$title" --label bug --label dependencies --body-file "$body"
    fi ;;
esac
