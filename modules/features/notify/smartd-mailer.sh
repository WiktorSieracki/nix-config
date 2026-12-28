# smartd's `mailer`: it gets a mail with the disk's full report on stdin and the
# short facts in the environment. Only the short facts go to the phone.
cat > /dev/null
notify-phone "$HOSTNAME: disk problem" "${SMARTD_DEVICESTRING:-unknown disk}: ${SMARTD_FAILTYPE:-unknown failure}" ||
  echo "could not send the message about ${SMARTD_DEVICESTRING:-a disk}" >&2
