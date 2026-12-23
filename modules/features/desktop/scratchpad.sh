# Hide and show windows on niri, which has no minimize.
#
#   scratchpad toggle <app-id regex> <command...>
#                    show or hide one app's window; runs the command if it has none
#   scratchpad hide  hide the focused window
#   scratchpad show  bring back the window `hide` hid last
#
# A hidden window is parked, still running, on a workspace named "scratch".
# That workspace is created on demand from the monitor's trailing empty one and
# loses its name (so niri drops it) once empty. A permanent one would occupy a
# regular Mod+<n> slot, and hiding a window while working there would be a no-op.
runtime="${XDG_RUNTIME_DIR:-/tmp}"
# Ids of windows hidden with `hide`, oldest first. Toggled apps are left out: they
# have their own key. niri's own focus timestamps are debounced,
# so they can't tell which of two quickly hidden windows went last.
order="$runtime/scratchpad-order-$(basename "${NIRI_SOCKET:-none}")"

# Serialize key presses: overlapping runs would act on stale window lists.
exec 9>"$order.lock"
flock 9

# Talks to the socket directly because only raw IPC accepts workspace ids;
# `niri msg` takes an index, which it resolves on the wrong monitor.
action() {
  local reply
  reply=$(printf '{"Action":%s}\n' "$1" | socat -t 2 - "UNIX-CONNECT:$NIRI_SOCKET")
  case $reply in
    '{"Ok":'*) ;;
    *) echo "scratchpad: niri rejected $1: $reply" >&2; return 1 ;;
  esac
}

workspaces() { niri msg -j workspaces; }
windows() { niri msg -j windows; }

hide() { # <window id>
  local id=$1 all output scratch
  all=$(workspaces)
  output=$(windows | jq -r --argjson w "$id" --argjson ws "$all" '
    (.[] | select(.id == $w).workspace_id) as $i | $ws[] | select(.id == $i).output')
  scratch=$(jq -c '.[] | select(.name == "scratch")' <<<"$all")

  # Someone is looking at it: it becomes an ordinary workspace, a new one takes over.
  if [ -n "$scratch" ] && [ "$(jq .is_active <<<"$scratch")" = true ]; then
    action "{\"UnsetWorkspaceName\":{\"reference\":{\"Id\":$(jq .id <<<"$scratch")}}}"
    scratch=""
  fi

  if [ -n "$scratch" ]; then
    scratch=$(jq .id <<<"$scratch")
  else
    scratch=$(workspaces | jq --arg o "$output" '
      map(select(.output == $o and .name == null and .active_window_id == null and (.is_active | not)))
      | max_by(.idx).id')
    action "{\"SetWorkspaceName\":{\"name\":\"scratch\",\"workspace\":{\"Id\":$scratch}}}"
  fi

  action "{\"MoveWindowToWorkspace\":{\"window_id\":$id,\"reference\":{\"Id\":$scratch},\"focus\":false}}"
  # Keep it below the workspaces in use, so Mod+<n> doesn't land on it.
  action "{\"MoveWorkspaceToIndex\":{\"index\":100,\"reference\":{\"Id\":$scratch}}}"
}

show() { # <window id>
  local id=$1 target empty
  target=$(workspaces | jq '.[] | select(.is_focused).id')
  # move's focus only follows an already-focused window, so focus explicitly.
  action "{\"MoveWindowToWorkspace\":{\"window_id\":$id,\"reference\":{\"Id\":$target},\"focus\":true}}"
  action "{\"FocusWindow\":{\"id\":$id}}"
  empty=$(workspaces | jq '.[] | select(.name == "scratch" and .active_window_id == null).id')
  if [ -n "$empty" ]; then
    action "{\"UnsetWorkspaceName\":{\"reference\":{\"Id\":$empty}}}"
  fi
  touch "$order"
  sed -i "/^$id\$/d" "$order"
}

# With several windows of one app: the focused one, else the oldest.
find_app() { # <app-id regex>
  windows | jq --arg a "$1" '
    map(select(.app_id // "" | test($a; "i"))) | sort_by((.is_focused | not), .id) | first.id // empty'
}

case "${1:-}" in
  toggle)
    app=$2
    shift 2
    id=$(find_app "$app")
    if [ -z "$id" ]; then
      # Ignore impatient presses while the app is still starting. This is a lock
      # of its own, so other windows can be hidden in the meantime, and the app
      # must inherit neither, or no later key press would get through.
      exec 8>"$order.start-$(printf '%s' "$app" | tr -c '[:alnum:]' _)"
      flock -n 8 || exit 0
      exec 9>&-
      (
        for _ in $(seq 150); do
          [ -n "$(find_app "$app")" ] && break
          sleep 0.1
        done
      ) &
      # Become the app instead of starting it: sandboxed ones (Todoist runs in
      # bwrap --die-with-parent) are killed as soon as their launcher exits.
      exec "$@" 8>&-
    fi
    # A floating window is in the way whenever its workspace is on screen. A tiled
    # one may be scrolled out of view, so unless focused it is brought up instead.
    in_the_way=$(jq -n --argjson w "$id" --argjson win "$(windows)" --argjson ws "$(workspaces)" '
      ($win[] | select(.id == $w)) as $i
      | $i.is_focused or ($i.is_floating and any($ws[]; .id == $i.workspace_id and .is_active))')
    if [ "$in_the_way" = true ]; then hide "$id"; else show "$id"; fi
    ;;
  hide)
    id=$(windows | jq '.[] | select(.is_focused).id')
    if [ -n "$id" ]; then
      hide "$id"
      echo "$id" >>"$order"
    fi
    ;;
  show)
    touch "$order"
    id=$(jq -n --rawfile order "$order" \
      --argjson win "$(windows)" --argjson ws "$(workspaces)" '
      ($ws | map(select(.name == "scratch" and (.is_focused | not)).id)) as $s
      | ($win | map(select(.workspace_id | IN($s[])).id)) as $hidden
      | $order | split("\n") | map(select(. != "") | tonumber | select(IN($hidden[])))
      | last // empty')
    if [ -n "$id" ]; then show "$id"; fi
    ;;
  *)
    echo "usage: scratchpad toggle <app-id regex> <command...> | hide | show" >&2
    exit 2
    ;;
esac
