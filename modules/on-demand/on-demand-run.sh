# Starts a program that is downloaded on first use. Called by the stubs that
# on-demand.nix generates:
#   on-demand-run --name Blender --icon <name> --root blender \
#     --drv <recipe> --output out --out <store path> -- <exe> [args]
# writeShellApplication adds the shebang and strict mode.

while [ "$1" != -- ]; do
  case "$1" in
    --name) name=$2 ;;
    --icon) icon=$2 ;;
    --root) root=$2 ;;
    --drv) drv=$2 ;;
    --output) output=$2 ;;
    --out) out=$2 ;;
    *) echo "on-demand-run: unknown option $1" >&2; exit 2 ;;
  esac
  shift 2
done
shift

state="${XDG_STATE_HOME:-$HOME/.local/state}/on-demand"
base="$state/$root"
# Nix appends the output name to the link unless it is `out`.
link="$base"
[ "$output" = out ] || link="$base-$output"

# The link is a GC root, so an opened program survives `nh clean`. Its mtime is
# the last use: on-demand.nix lets systemd-tmpfiles drop links unused for a month.
if [ -e "$out" ] && [ "$(readlink "$link")" = "$out" ]; then
  touch -h "$link"
  exec "$@"
fi

mkdir -p "$state"
id=""
# notify <urgency> <percent or empty> <text>: one notification, updated in place.
# Never fatal: without a notification service the terminal still shows the text.
notify() {
  if [ -t 2 ]; then printf '\r\033[K%s: %s' "$name" "$3" >&2; else echo "$name: $3" >&2; fi
  local args=(--app-name "$name" --icon "$icon" --urgency "$1" --print-id)
  [ -z "$id" ] || args+=(--replace-id "$id")
  [ -z "$2" ] || args+=(--hint "int:value:$2")
  id=$(timeout 2 notify-send "${args[@]}" "$name" "$3" 2>/dev/null) || true
}
fail() {
  notify critical "" "$1"
  [ ! -t 2 ] || echo >&2
  exit 1
}

exec 9>"$base.lock"
if ! flock --nonblock 9; then
  notify normal "" "Already downloading."
  exit 0
fi

if [ ! -e "$out" ]; then
  # Without a network Nix would fall back to compiling from source.
  if ! curl --silent --fail --head --max-time 8 --output /dev/null \
    "${ON_DEMAND_PROBE_URL:-https://cache.nixos.org/nix-cache-info}"; then
    fail "Not downloaded yet, and there is no connection to the download server."
  fi
  notify normal 0 "Downloading…"
fi

errors=$(mktemp)
trap 'rm -f "$errors"' EXIT

# Reads Nix's JSON log; prints "<percent> <text>" whenever it moved by 5 %, and
# collects error messages. Activity 100 copies one path and reports its bytes
# (result 105); result 106 announces the total. Activity 105 is a local build.
progress() {
  gawk -v errors="$errors" '
    function num(re, m) { return match($0, re, m) ? m[1] + 0 : 0 }
    function gb(b) { return sprintf(b < 1e9 ? "%.0f MB" : "%.1f GB", b < 1e9 ? b / 1e6 : b / 1e9) }
    /"action":"result".*"type":106}/ {
      if (match($0, /"fields":\[100,([0-9]+)\]/, m)) total = m[1] + 0
      next
    }
    /"action":"result".*"type":105}/ {
      id = num("\"id\":([0-9]+)")
      if (!(id in copying)) next
      now = num("\"fields\":\\[([0-9]+)")
      done += now - copying[id]; copying[id] = now
      if (total < 1) next
      pct = int(100 * done / total); if (pct > 100) pct = 100
      if (pct >= shown + 5) {
        shown = pct
        print pct, "Unpacked " gb(done) " of " gb(total) "."; fflush()
      }
      next
    }
    /"action":"start"/ && /"type":100}/ { copying[num("\"id\":([0-9]+)")] = 0; next }
    /"action":"start"/ && /"type":105}/ && !building {
      building = 1; print 100, "Putting it together…"; fflush(); next
    }
    /"action":"msg"/ && /"level":0/ { print > errors; fflush(errors) }
    !/^@nix/ { print > errors; fflush(errors) }
  '
}

if ! nix build --extra-experimental-features "nix-command flakes" \
  --log-format internal-json --out-link "$base" "$drv^$output" 2>&1 >/dev/null 9>&- |
  progress |
  while read -r pct text; do notify normal "$pct" "$text"; echo "$id" >"$base.id"; done; then
  reason=$(sed 's/\\u001b\[[0-9;]*m//g; s/\\n/ /g; s/.*"msg":"//; s/","raw_msg":.*//; s/"}$//' "$errors" | tail -n 1 | cut -c1-300)
  fail "Could not be prepared. ${reason:-See the terminal output of: nix build $drv}"
fi

# The loop ran in a subshell, so its notification id comes back through a file.
if [ -s "$base.id" ]; then
  id=$(<"$base.id")
  notify low 100 "Ready."
  [ ! -t 2 ] || echo >&2
fi
rm -f "$base.id" "$errors"
exec 9>&-
exec "$@"
