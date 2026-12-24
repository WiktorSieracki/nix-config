#!/usr/bin/env bash
# Replaces the installer in the rolling release `latest`.
# usage: publish-iso.sh <iso-file> <store-path> <commit>
#
# The new files are uploaded under temporary names and take over only when they
# are complete, so a run that is cancelled or fails leaves the previous ISO
# downloadable. The notes come last: they name the image, and the next run
# compares against them.
set -euo pipefail
iso=$1 store_path=$2 commit=$3
repo=$GITHUB_REPOSITORY

# GitHub rejects release files of 2 GiB and more.
size=$(stat -Lc %s "$iso")
echo "ISO size: $size bytes"
if [ "$size" -ge 2147483648 ]; then
  echo "ISO is >= 2 GiB, GitHub will reject it. The image has grown something it should not carry." >&2
  exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ln -s "$(realpath "$iso")" "$tmp/nixos.iso.new"
echo "$(sha256sum <"$iso" | cut -d' ' -f1)  nixos.iso" >"$tmp/checksums.txt.new"
cat >"$tmp/notes.md" <<EOF
Minimal NixOS installer (host \`iso\`), built automatically from \`main\`.
It carries the installer floor only: \`git\`, \`fish\`, \`nmtui\`, partitioning
tools and a Polish console keymap. The desktop is not on the image; it is
fetched at install time.

Commit: $commit
Image: \`$store_path\`

A new image is published only when its content changes, so an older commit here
means that nothing on the installer changed since.

Verify the download:
\`\`\`
sha256sum -c checksums.txt
\`\`\`

Boot it (console login: \`wiktor\` / \`nixos\`), get networking up with
\`nmtui\`, partition, mount under \`/mnt\`, then install the host you want. sshd
on the image accepts wiktor's key only; the console password does not work over
the network:
\`\`\`
sudo nixos-install --flake github:$repo#desktopNixos
sudo nixos-install --flake github:$repo#laptopNixos
\`\`\`
No cache flags needed: the image itself carries the \`wiktor-nixos\`,
\`nix-community\` and \`numtide\` substituters in its own \`nix.settings\`, so the
closure comes down from cache instead of being built on the fresh machine.
EOF

if ! gh release view latest --repo "$repo" >/dev/null 2>&1; then
  gh release create latest --repo "$repo" --title "Latest installer ISO" --notes ""
fi
gh release upload latest --repo "$repo" --clobber "$tmp/nixos.iso.new" "$tmp/checksums.txt.new"

# id<TAB>name of everything in the release
assets=$(gh api "repos/$repo/releases/tags/latest" --jq '.assets[] | "\(.id)\t\(.name)"')
while IFS=$'\t' read -r id name; do
  case "$name" in
    *.new) ;;
    # The previous image, and whatever older layouts of this release left behind.
    *) gh api -X DELETE "repos/$repo/releases/assets/$id" ;;
  esac
done <<<"$assets"
while IFS=$'\t' read -r id name; do
  case "$name" in
    *.new) gh api -X PATCH "repos/$repo/releases/assets/$id" -f name="${name%.new}" >/dev/null ;;
  esac
done <<<"$assets"

gh release edit latest --repo "$repo" --title "Latest installer ISO" --notes-file "$tmp/notes.md"
