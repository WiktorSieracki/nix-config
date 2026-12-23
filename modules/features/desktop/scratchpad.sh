# Hide and show windows on niri, which has no minimize.
#
#   scratchpad term  toggle the quake-style terminal (spawned on first use)
#   scratchpad hide  hide the focused window
#   scratchpad show  bring back the most recently hidden window
#
# A hidden window is parked, still running, on a workspace named "scratch".
# That workspace is created on demand from the monitor's trailing empty one and
# loses its name (so niri drops it) once empty. A permanent one would occupy a
# regular Mod+<n> slot, and hiding a window while working there would be a no-op.
#
# Must be a valid GTK application ID (reverse-DNS, >=2 dot-separated segments),
# otherwise ghostty rejects --class and falls back to its default app-id.
app_id="com.quickterm.Scratchpad"
runtime="${XDG_RUNTIME_DIR:-/tmp}"
# Ids of hidden windows, oldest first. niri's own focus timestamps are debounced,
# so they can't tell which of two quickly hidden windows went last.
order="$runtime/scratchpad-order-$(basename "${NIRI_SOCKET:-none}")"

# Serialize key presses: overlapping runs would act on stale window lists. A
# second `term` press while the terminal is still starting is dropped, otherwise
# it would hide the terminal the moment it appears.
exec 9>"$order.lock"
if [ "${1:-}" = term ]; then
  flock -n 9 || exit 0
else
  flock 9
fi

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
  echo "$id" >>"$order"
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
}

find_term() { windows | jq --arg a "$app_id" 'map(select(.app_id == $a)) | first.id // empty'; }

case "${1:-}" in
  term)
    id=$(find_term)
    if [ -z "$id" ]; then
      # A dedicated instance: joining the shared gtk-single-instance server would
      # inherit that server's app-id and never match the window-rule. It must not
      # inherit the lock, or no later key press would get through.
      ghostty --class="$app_id" --gtk-single-instance=false \
        --window-width=110 --window-height=32 9>&- &
      # Hold the lock until it is up, so an impatient second press is dropped.
      for _ in $(seq 50); do
        [ -n "$(find_term)" ] && break
        sleep 0.1
      done
      exit 0
    fi
    visible=$(jq -n --argjson w "$id" --argjson win "$(windows)" --argjson ws "$(workspaces)" '
      ($win[] | select(.id == $w).workspace_id) as $i | $ws[] | select(.id == $i).is_active')
    if [ "$visible" = true ]; then hide "$id"; else show "$id"; fi
    ;;
  hide)
    id=$(windows | jq '.[] | select(.is_focused).id')
    if [ -n "$id" ]; then hide "$id"; fi
    ;;
  show)
    # The terminal is left out: it has its own key.
    touch "$order"
    id=$(jq -n --rawfile order "$order" --arg a "$app_id" \
      --argjson win "$(windows)" --argjson ws "$(workspaces)" '
      ($ws | map(select(.name == "scratch" and (.is_focused | not)).id)) as $s
      | ($win | map(select(.app_id != $a and (.workspace_id | IN($s[]))).id)) as $hidden
      | ($order | split("\n") | map(select(. != "") | tonumber)) as $o
      | $hidden | max_by(. as $i | $o | rindex($i) // -1) // empty')
    if [ -n "$id" ]; then
      show "$id"
      sed -i "/^$id\$/d" "$order"
    fi
    ;;
  *)
    echo "usage: scratchpad term|hide|show" >&2
    exit 2
    ;;
esac
