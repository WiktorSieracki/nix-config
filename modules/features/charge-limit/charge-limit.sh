# charge-limit limit|full|status: where the battery stops charging.
#
# The kernel offers this only for models whose firmware can do it. Without it
# there is nothing to set, and that is not an error.
supplies=${CHARGE_LIMIT_SUPPLIES:-/sys/class/power_supply}
limit=${CHARGE_LIMIT_PERCENT:-80}

usage() {
  echo "usage: charge-limit limit|full|status" >&2
  exit 2
}
[ $# -eq 1 ] || usage
case $1 in limit | full | status) ;; *) usage ;; esac

# Dell keeps the thresholds only in the mode "Custom". The list marks the
# current mode with brackets: "Trickle [Standard] Custom".
set_mode() {
  local file=$1/charge_types mode=$2
  [ -e "$file" ] || return 0
  tr -d '[]' <"$file" | tr ' ' '\n' | grep -qx "$mode" || return 0
  echo "$mode" >"$file"
}

found=
for battery in "$supplies"/BAT*; do
  end=$battery/charge_control_end_threshold
  start=$battery/charge_control_start_threshold
  [ -e "$end" ] || continue
  found=1
  name=${battery##*/}
  case $1 in
    limit)
      set_mode "$battery" Custom
      # Start first: it always has to be below the end. The gap keeps the
      # battery from charging again and again for one percent.
      if [ -e "$start" ]; then echo $((limit - 10)) >"$start"; fi
      echo "$limit" >"$end"
      echo "$name stops charging at $limit %"
      ;;
    full)
      echo 100 >"$end"
      if [ -e "$start" ]; then echo 95 >"$start"; fi
      set_mode "$battery" Standard
      echo "$name charges to 100 % until it is unplugged or the laptop restarts"
      ;;
    status) echo "$name: $(cat "$battery/capacity") %, stops at $(cat "$end") %" ;;
  esac
done
[ -n "$found" ] || echo "This machine has no battery with a charge limit."
