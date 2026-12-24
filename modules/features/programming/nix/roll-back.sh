# Go back to the version before the running one, after naming both.
versions=$(nixos-rebuild list-generations --json)
describe() {
  jq -r --argjson n "$1" '.[] | select(.generation == $n)
    | "version \(.generation) from \(.date[0:16]) (commit \((.configurationRevision // "unknown")[0:8]))"' <<<"$versions"
}
current=$(jq '.[] | select(.current) | .generation' <<<"$versions")
target=$(jq --argjson c "$current" '[.[].generation | select(. < $c)] | max // empty' <<<"$versions")
if [ -z "$target" ]; then
  echo "There is no older version to go back to."
  exit 1
fi

echo "Running now: $(describe "$current")"
echo "Go back to:  $(describe "$target")"
read -rp "Go back? [y/N] " answer
if [[ "$answer" != [yY]* ]]; then
  echo "Nothing changed."
  exit 0
fi
nh os rollback --to "$target"
