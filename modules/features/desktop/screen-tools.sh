# Grab something off the screen and put it on the clipboard.
#
#   screen-tools record  record a region; run again to stop. The file is copied,
#                        so it pastes straight into a chat or an upload field
#   screen-tools text    copy the text found in a region (OCR, Polish + English)
#   screen-tools color   copy the #hex color of a pixel

notify() { notify-send --app-name="Screen tools" "$@" || true; }

record() {
  local state="${XDG_RUNTIME_DIR:-/tmp}/screen-tools-recording" pid region dir file
  if pid=$(cat "$state" 2>/dev/null) && [ "$(cat "/proc/$pid/comm" 2>/dev/null)" = wf-recorder ]; then
    # SIGINT makes wf-recorder finish the file; the run that started it reports.
    kill -INT "$pid"
    return
  fi

  region=$(slurp) || return 0
  dir="$(xdg-user-dir VIDEOS)/Recordings"
  mkdir -p "$dir"
  file="$dir/$(date +%Y-%m-%d_%H-%M-%S).mp4"
  # H.264 with 4:2:0 color (what browsers and chats play) needs even dimensions.
  # A constant frame rate without damage tracking, because otherwise it waits for
  # the screen to change and, on a still one, neither records nor stops.
  wf-recorder --no-damage --framerate 30 -g "$region" -f "$file" -c libx264 -x yuv420p \
    -F "crop=trunc(iw/2)*2:trunc(ih/2)*2" &
  pid=$!
  echo "$pid" >"$state"
  notify "Recording" "Press the shortcut again to stop."
  wait "$pid" || true
  rm -f "$state"
  if [ -s "$file" ]; then
    printf 'file://%s\r\n' "$file" | wl-copy --type text/uri-list
    notify "Recording saved and copied" "$file"
  else
    notify --urgency=critical "Recording failed" "wf-recorder wrote no file."
  fi
}

text() {
  local region found
  region=$(slurp) || return 0
  # Upscaled, because tesseract misreads text at normal screen size.
  found=$(grim -s 3 -g "$region" - | tesseract stdin stdout -l pol+eng 2>/dev/null)
  if [ -n "${found//[[:space:]]/}" ]; then
    printf '%s' "$found" | wl-copy
    notify "Text copied" "$found"
  else
    notify "No text found"
  fi
}

color() {
  local hex
  hex=$(niri msg -j pick-color | jq -r '
    def hex: (. * 255 | round) as $n | "0123456789abcdef" as $d
      | $d[($n / 16 | floor):($n / 16 | floor) + 1] + $d[$n % 16:$n % 16 + 1];
    if . == null then empty else "#" + (.rgb | map(hex) | add) end')
  [ -n "$hex" ] || return 0
  printf '%s' "$hex" | wl-copy
  notify "Color copied" "$hex"
}

case "${1:-}" in
  record | text | color) "$1" ;;
  *)
    echo "usage: screen-tools record|text|color" >&2
    exit 2
    ;;
esac
