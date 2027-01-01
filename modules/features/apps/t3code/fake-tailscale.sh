# Stand-in for the `tailscale` client in the t3code-server feature test: a VM
# has no tailnet to join. It answers the calls T3 Code makes, and
# fails like the real client until the test creates `$state/up`.
state=/var/lib/fake-tailscale
log() {
  local code=$?
  echo "$(date +%T) exit=$code $args" >> "$state/calls"
}
trap log EXIT
args="$*"

if [ ! -e "$state/up" ]; then
  echo "failed to connect to local Tailscale service; is Tailscale running?" >&2
  exit 1
fi

case "$args" in
  "status --json")
    echo '{"BackendState":"Running","Self":{"DNSName":"machine.test.ts.net.","TailscaleIPs":["100.64.0.1"],"CapMap":{"https":null}}}'
    ;;
  "serve status --json")
    if [ -e "$state/serve.json" ]; then cat "$state/serve.json"; else echo '{}'; fi
    ;;
  "serve --bg --https=443 http://"*)
    jq -n --arg proxy "${args##* }" '{
      TCP: {"443": {HTTPS: true}},
      Web: {"machine.test.ts.net:443": {Handlers: {"/": {Proxy: $proxy}}}}
    }' > "$state/serve.json"
    ;;
  *)
    echo "fake tailscale: unexpected arguments: $args" >&2
    exit 2
    ;;
esac
