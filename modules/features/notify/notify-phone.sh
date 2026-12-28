# notify-phone TITLE [TEXT]: a push message to the phone, over the ntfy protocol.
# The whole topic URL is the secret: whoever knows it can read and send.
url_file=${NOTIFY_URL_FILE:-/run/secrets/notifyUrl}

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "usage: notify-phone TITLE [TEXT]" >&2
  exit 2
fi
if [ ! -r "$url_file" ]; then
  echo "notify-phone: cannot read the topic URL in $url_file" >&2
  exit 1
fi

title=${1//[$'\r\n']/ }
# Not an argument: other accounts can read those. Retries cover a network that
# is only just coming up; after that the message is lost.
curl --config <(printf 'url = "%s"\n' "$(<"$url_file")") \
  --fail --silent --show-error --output /dev/null \
  --max-time 10 --retry 5 --retry-delay "${NOTIFY_RETRY_DELAY:-10}" --retry-all-errors \
  --header "Title: $title" --data-binary "${2:-$1}"
