#!/bin/bash

# Rewrites the https remotes of the current repository to ssh:
# https://[user[:token]@]host/path -> git@host:path

remotes=$(git remote) || exit

while IFS= read -r name; do
  url=$(git remote get-url "$name") || continue
  [[ $url == https://*/* ]] || continue

  address=${url#https://}
  path=${address#*/}
  host=${address%%/*}
  host=${host##*@} # credentials are neither kept nor printed

  if [[ $host == *:* ]]; then
    echo "Skipped $name: the ssh port of $host is not known"
    continue
  fi

  git remote set-url "$name" "git@$host:$path" &&
    echo "Updated $name from https://$host/$path to git@$host:$path"
done < <(printf '%s' "${remotes:+$remotes$'\n'}")
