# Grab something off the screen and put it on the clipboard.
#
#   screen-tools record  record a region; run again to stop. The file is copied,
#                        so it pastes straight into a chat or an upload field
#   screen-tools text    copy the text found in a region (OCR, Polish + English)
#   screen-tools color   copy the #hex color of a pixel

notify() { notify-send --app-name="Screen tools" "$@" || true; }

record() {
  local state="${XDG_RUNTIME_DIR:-/tmp}/screen-tools-recording" run region dir file
  local pid="" stopped=false nvenc=false status=0
  # The file names the run that records, not its wf-recorder: that run may be
  # between two attempts and has to know that it was asked to stop.
  if run=$(cat "$state" 2>/dev/null) && [ "$(cat "/proc/$run/comm" 2>/dev/null)" = screen-tools ]; then
    kill -USR1 "$run"
    return
  fi

  region=$(slurp) || return 0
  dir="$(xdg-user-dir VIDEOS)/Recordings"
  mkdir -p "$dir"
  file="$dir/$(date +%Y-%m-%d_%H-%M-%S).mp4"
  # SIGINT makes wf-recorder finish the file.
  trap 'stopped=true; [ -z "$pid" ] || kill -INT "$pid" 2>/dev/null || true' USR1
  echo "$$" >"$state"

  start() {
    # H.264 with 4:2:0 color (what browsers and chats play) needs even dimensions.
    # A constant frame rate without damage tracking, because otherwise it waits for
    # the screen to change and, on a still one, neither records nor stops.
    # --overwrite, because the second attempt would otherwise ask about the file.
    wf-recorder --overwrite --no-damage --framerate 30 -g "$region" -f "$file" \
      -F "crop=trunc(iw/2)*2:trunc(ih/2)*2" "$@" 2>"$state.log" &
    pid=$!
  }
  finish() {
    # A stop interrupts `wait` as well, and wf-recorder ignores SIGINT until it
    # has started up, hence the loop.
    while kill -0 "$pid" 2>/dev/null; do
      if $stopped; then
        kill -INT "$pid" 2>/dev/null || true
        sleep 0.05
      else
        wait "$pid" || true
      fi
    done
    status=0
    wait "$pid" || status=$?
    pid=""
    cat "$state.log" >&2
  }
  # The recording itself is the test whether NVENC works: when the encoder does
  # not open (driver updated without a reboot, no session or memory left, region
  # too small or too big), wf-recorder exits with an error before it creates the
  # file, and the processor takes over.
  if [ -e /dev/nvidiactl ]; then
    nvenc=true
    start -c h264_nvenc -x bgr0 -p profile=high -p rc=vbr -p cq=25 -p b=0
  else
    start -c libx264 -x yuv420p
  fi
  notify "Recording" "Press the shortcut again to stop." &
  finish
  if $nvenc && ! $stopped && [ "$status" -ne 0 ] && [ ! -s "$file" ]; then
    start -c libx264 -x yuv420p
    finish
  fi
  rm -f "$state"

  # An encoder that dies on the way does not end wf-recorder: it reports every
  # frame it loses, and success in the end.
  local early=false
  if ! $stopped || [ "$status" -ne 0 ] ||
    grep -qE "^error (sending a frame for|during) encoding" "$state.log"; then
    early=true
  fi
  rm -f "$state.log"
  # Stopped before the first frame: the media part of the file is only a header.
  if [ -s "$file" ] && [ "$(od -An -tx1 -j40 -N8 "$file" | tr -d ' ')" = 000000086d646174 ]; then
    rm -f "$file"
  fi
  if [ ! -s "$file" ]; then
    if $stopped; then
      notify "Nothing recorded" "Stopped before the first frame."
    else
      notify --urgency=critical "Recording failed" "wf-recorder wrote no file."
    fi
  elif $early; then
    notify --urgency=critical "Recording ended early" "The file may be cut or not play: $file"
  else
    printf 'file://%s\r\n' "$file" | wl-copy --type text/uri-list
    notify "Recording saved and copied" "$file"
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
