# A small terminal window for one list or program: popup <name> <COLSxROWS> <command…>
# Under niri the window floats, and opening it a second time closes it.
#
# foot instead of the default terminal, because it opens about 5 times faster
# (niri/notes.md). It takes its colors from the ghostty theme noctalia writes, so
# the two look the same.
name=$1 size=$2
shift 2
app_id="popup.$name"

if [ -n "${NIRI_SOCKET:-}" ]; then
  id=$(niri msg -j windows | jq --arg id "$app_id" 'map(select(.app_id == $id)) | first.id // empty')
  if [ -n "$id" ]; then
    exec niri msg action close-window --id "$id"
  fi
fi

theme="${XDG_CONFIG_HOME:-$HOME/.config}/ghostty/themes/noctalia"
[ -r "$theme" ] || theme=/dev/null
# FONTCONFIG_FILE only for foot itself: the program inside may start others.
exec env FONTCONFIG_FILE="$POPUP_FONTS" foot --app-id="$app_id" --title="${name^}" --window-size-chars="$size" \
  --config=<(awk -F ' *= *' '
    BEGIN { print "font=JetBrains Mono:size=12\npad=8x8\n[colors-dark]" }
    { sub(/#/, "", $NF) }
    $1 == "palette" { print ($2 < 8 ? "regular" $2 : "bright" $2 - 8) "=" $NF }
    $1 == "background" || $1 == "foreground" { print $1 "=" $NF }
    $1 == "cursor-color" { cursor = $NF }
    $1 == "cursor-text" { print "cursor=" $NF " " cursor }
  ' "$theme") env -u FONTCONFIG_FILE "$@"
