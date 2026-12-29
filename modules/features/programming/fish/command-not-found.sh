# fish_command_not_found handler: says what to run instead of just failing.
#   1. a package ships exactly this binary (nix-index)  -> `nix shell` commands
#   2. otherwise, name/description search -> installed commands first, then
#      nixpkgs packages. `hetzner` finds `hcloud` this way.
cmd=$1
limit=5

not_found() {
  echo "$cmd: command not found" >&2
}

# Same guard as nix-index's own handler: pipes and Midnight Commander get the
# plain message. So does a path or a line break, which no package could provide.
if [ -n "${MC_SID-}" ] || ! [ -t 1 ] || [[ $cmd == *[/$'\n']* ]]; then
  not_found
  exit 127
fi

not_found

# Attribute names, shortest (usually the canonical package) first. Sub-attrs
# like tests.* or haskellPackages.* only count when nothing top-level has it.
attrs=$(nix-locate --minimal --no-group --type x --type s --whole-name --at-root "/bin/$cmd" 2>/dev/null | sed 's/\.out$//' || true)
top_level=$(grep -v '\.' <<<"$attrs" || true)
[ -n "$top_level" ] && attrs=$top_level
if [ -n "$attrs" ]; then
  echo "Provided by:" >&2
  awk '{ print length, $0 }' <<<"$attrs" | sort -n | cut -d' ' -f2- | head -n "$limit" |
    while read -r attr; do
      echo "  nix shell nixpkgs#$attr -c $cmd" >&2
    done
  exit 127
fi

# Two letters match half of nixpkgs.
[ "${#cmd}" -ge 3 ] || exit 127

# rank <TAB> attr <TAB> description: installed, then name match, then description
# match. The list is made at build time (fish.nix): attr, pname, description.
ranked=$(
  { LC_ALL=C grep -iF -e "$cmd" "$PACKAGE_LIST" || true; } | cut -f1,3 |
    while IFS=$'\t' read -r attr description; do
      if command -v "$attr" >/dev/null; then
        rank=0
      elif [[ ${attr,,} == *"${cmd,,}"* ]]; then
        rank=1
      else
        rank=2
      fi
      printf '%s\t%s\t%s\n' "$rank" "$attr" "$description"
    done | sort -t$'\t' -k1,1n -k2,2
)
[ -n "$ranked" ] || exit 127

total=$(wc -l <<<"$ranked")
heading=
while IFS=$'\t' read -r rank attr description; do
  if [ "$rank" -eq 0 ]; then
    wanted="Installed, did you mean:"
    suggestion=$attr
  else
    wanted="In nixpkgs:"
    suggestion="nix shell nixpkgs#$attr"
  fi
  if [ "$wanted" != "$heading" ]; then
    heading=$wanted
    echo "$heading" >&2
  fi
  printf '  %-32s %s\n' "$suggestion" "${description:0:70}" >&2
done < <(head -n "$limit" <<<"$ranked")
if [ "$total" -gt "$limit" ]; then
  echo "...and $((total - limit)) more: nix search nixpkgs $cmd" >&2
fi
exit 127
