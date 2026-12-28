# notify-failure UNIT: started by systemd (OnFailure=) when UNIT has failed.
# Sends the name and the result only. Log lines can hold private data.
unit=$1
result=${MONITOR_SERVICE_RESULT:-}
code=${MONITOR_EXIT_CODE:-}
status=${MONITOR_EXIT_STATUS:-}
echo "$unit: result=$result code=$code status=$status"

# The unit never ran: something it depends on failed or was skipped. A
# dependency that failed sends a message of its own.
if [ -z "$result" ] || [ "$result" = success ]; then
  exit 0
fi

# 128 + SIGINT or SIGTERM: a program that was told to stop and says so in its
# exit status. T3 Code does that at every `nh os switch` (130).
if [ "$code" = exited ] && { [ "$status" = 130 ] || [ "$status" = 143 ]; }; then
  exit 0
fi

# One message until the unit has been quiet for an hour, then a reminder a day
# for one that never stops failing. The file holds the time of the last message,
# its mtime is the time of the last failure.
quiet=3600
reminder=86400
seen=$RUNTIME_DIRECTORY/$unit
now=$(date +%s)
if [ -e "$seen" ]; then
  last_failure=$(stat --format %Y "$seen")
  last_message=$(<"$seen")
  if ((now - last_failure < quiet && now - last_message < reminder)); then
    touch "$seen"
    exit 0
  fi
fi

if [ "$UID" = 0 ]; then
  owner="system service"
else
  owner="service of $(id -un)"
fi
detail="Result: $result"
[ -z "$status" ] || detail+=" ($code, $status)"

# A sender that fails would only add a second failure to the first one.
if notify-phone "$HOSTNAME: $unit failed" "$owner. $detail"; then
  echo "$now" > "$seen"
else
  echo "could not send the message about $unit" >&2
fi
