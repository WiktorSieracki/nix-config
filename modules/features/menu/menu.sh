# One searchable list of everything this system can do.
#
#   menu          open it in a small window; the same key closes it
#   menu list     the list itself, in this terminal
#   menu entries  print the rows: display, mode, command (tab-separated)
#   menu try <feature>   run a feature that is off, without installing it
#
# MENU_ENTRIES and MENU_OFF are written by menu.nix.

flake=${NH_FLAKE:-$HOME/.config/nix-config}

apps() {
  local dirs
  IFS=: read -ra dirs <<<"${XDG_DATA_HOME:-$HOME/.local/share}:${XDG_DATA_DIRS:-/run/current-system/sw/share}"
  # An app in several directories counts once, the first one wins, as in any
  # launcher. gawk's ENDFILE judges a file when it has been read.
  # shellcheck disable=SC2016 # that is gawk's $
  # find fails for directories that are not there; that is normal.
  { find -L "${dirs[@]/%//applications}" -maxdepth 1 -name '*.desktop' -print0 2>/dev/null || true; } |
    xargs -0r gawk -F= '
      BEGINFILE { if (ERRNO) nextfile; name = ""; hidden = 0; inside = 0 }
      /^\[/ { inside = ($0 == "[Desktop Entry]"); next }
      !inside { next }
      $1 == "Name" { name = substr($0, 6) }
      ($1 == "NoDisplay" || $1 == "Hidden") && $2 == "true" { hidden = 1 }
      ENDFILE {
        id = FILENAME; sub(/.*\//, "", id)
        if (!seen[id]++ && name != "" && !hidden) printf "Apps\t%s\topen\t\tgio launch %s\n", name, FILENAME
      }' | sort -f
}

# group, label, mode, desktop, command → display, mode, command
rows() {
  { cat "$MENU_ENTRIES"; apps; cat "$MENU_OFF"; } |
    gawk -F'\t' -v desktops=":${XDG_CURRENT_DESKTOP:-}:" '
      $4 == "" || index(desktops, ":" $4 ":") {
        printf "%-44s \033[2m%s\033[0m\t%s\t%s\n", $2, $1, $3, $5
      }'
}

pick() {
  fzf --ansi --delimiter='\t' --with-nth=1 --no-sort --exact --ignore-case \
    --layout=reverse --info=hidden --color=16,bg+:-1 --no-scrollbar --gutter=' ' "$@"
}

# Outside this window, which closes now. The pause lets it disappear first, so
# it is not in a screenshot.
detach() {
  systemd-run --user --collect --quiet --setenv=PATH="$PATH" -- \
    bash -c "sleep 0.2; $1"
}

here() {
  clear
  bash -c "$1" || echo "(exit code $?)"
  read -rsp $'\nPress Enter to close.' || true
}

# The live sandbox has a machine for every feature; its package is built here
# from the same configuration, but nothing is switched on.
try() {
  local feature=$1 config out bin first="" dir kind
  kind=$(gawk -F'\t' -v f="$feature" '$2 == "Install " f { print $6 }' "$MENU_OFF")
  dir="${XDG_RUNTIME_DIR:-/tmp}/menu-try/$feature"
  config="$flake#nixosConfigurations.sandbox-$feature.config"
  echo "Getting $feature, without your settings for it. It is not installed."
  out=$(nix build --no-link --print-out-paths "$config.system.path" "$config.home-manager.users.tester.home.path")
  mkdir -p "$dir"
  for bin in $(gawk -F'\t' -v f="$feature" '$2 == "Install " f { print $7 }' "$MENU_OFF"); do
    for path in $out; do
      [ -x "$path/bin/$bin" ] || continue
      ln -sfn "$(readlink -f "$path/bin/$bin")" "$dir/$bin"
      first=${first:-$bin}
    done
  done
  [ -n "$first" ] || { echo "No program found in $feature."; return 1; }
  if [ "$kind" = gui ]; then
    detach "$dir/$first"
  else
    echo "Type '$first' to start it, 'exit' to leave."
    PATH="$dir:$PATH" bash
  fi
}

install() {
  local feature=$1 choice
  choice=$(printf '%s\n' "Try $feature once" "Keep $feature on this machine" | pick --prompt="$feature: ") || return 0
  case "$choice" in
    Try*) here "$(printf '%q try %q' "$0" "$feature")" ;;
    *)
      if command -v switchboard >/dev/null; then
        echo "Turn on '$feature' in the list, then save."
        here switchboard
      else
        here "main-agent 'Install the feature $feature for good, with the install-program skill.'"
      fi
      ;;
  esac
}

case "${1:-}" in
  "") exec popup menu 64x24 "$0" list ;;
  entries) rows ;;
  try) try "$2" ;;
  list)
    choice=$(rows | pick --prompt='menu: ') || exit 0
    IFS=$'\t' read -r _ mode command <<<"$choice"
    case "$mode" in
      open) detach "$command" ;;
      terminal) here "$command" ;;
      install) install "$command" ;;
    esac
    ;;
  *)
    echo "usage: menu [list | entries | try <feature>]" >&2
    exit 1
    ;;
esac
