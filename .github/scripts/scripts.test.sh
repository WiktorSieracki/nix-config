#!/usr/bin/env bash
# Self-tests of the CI scripts; run by the `coverage` job.
set -euo pipefail
dir=$(dirname "$0")
script="$dir/uncached-checks.sh"

ok='{"attr":"feature-b","cacheStatus":"notBuilt"}
{"attr":"feature-a","cacheStatus":"notBuilt"}
{"attr":"lint","cacheStatus":"notBuilt"}
{"attr":"feature-c","cacheStatus":"cached"}
{"attr":"feature-d","cacheStatus":"local"}'

expect() { # description, expected, actual
  [ "$2" = "$3" ] || { echo "FAIL $1: expected $2, got $3" >&2; exit 1; }
  echo "ok   $1"
}

expect "lists what is not cached, sorted" '["feature-a","feature-b","lint"]' "$(bash "$script" <<<"$ok")"
expect "leaves out named checks" '["feature-a","feature-b"]' "$(bash "$script" lint formatting <<<"$ok")"
expect "everything cached" '[]' "$(bash "$script" <<<'{"attr":"x","cacheStatus":"cached"}')"
if bash "$script" <<<'{"attr":"feature-x","error":"boom"}' 2>/dev/null; then
  echo "FAIL an evaluation error must fail" >&2; exit 1
fi
echo "ok   an evaluation error fails"
if bash "$script" </dev/null 2>/dev/null; then
  echo "FAIL empty input must fail" >&2; exit 1
fi
echo "ok   empty input fails"

verdict() { # coverage, hosts, plan, test, checks
  if COVERAGE=$1 HOSTS=$2 PLAN=$3 TEST=$4 CHECKS=$5 bash "$dir/ci-verdict.sh" >/dev/null; then echo pass; else echo fail; fi
}
s=success
expect "all green" pass "$(verdict $s $s $s $s '["a"]')"
expect "nothing to run" pass "$(verdict $s $s $s skipped '[]')"
expect "tests skipped although planned" fail "$(verdict $s $s $s skipped '["a"]')"
expect "red coverage" fail "$(verdict failure $s $s $s '["a"]')"
expect "red host" fail "$(verdict $s failure $s $s '["a"]')"
expect "red plan" fail "$(verdict $s $s failure skipped '')"
expect "red test" fail "$(verdict $s $s $s failure '["a"]')"
expect "cancelled test" fail "$(verdict $s $s $s cancelled '["a"]')"

# Hosts left for main, against stand-ins for the store: a recipe is a file with
# its closure, and every recipe is described in $STORE/recipes.
store=$(mktemp -d)
mkdir "$store/bin"
cat >"$store/bin/nix-store" <<'EOF'
#!/usr/bin/env bash
case "$2" in
  --requisites) cat "$STORE/$(basename "$3")" ;;
  --references) shift 2; for p in "$@"; do cat "$STORE/$(basename "$p").refs"; done ;;
esac
EOF
cat >"$store/bin/nix" <<'EOF'
#!/usr/bin/env bash
shift 2
for p in "$@"; do jq -c --arg p "$(basename "$p")" '{derivations: {($p): .[$p]}}' "$STORE/recipes"; done
EOF
chmod +x "$store/bin/"*
p() { printf "/nix/store/$(printf "$1%.0s" {1..32})-%s\n" "$2"; } # hash letter, name
recipe() { # hash letter, name, attributes, outputs
  jq -n --arg k "$(basename "$(p "$1" "$2.drv")")" --arg n "$2" --argjson a "$3" --argjson o "$4" \
    '{($k): {name: $n, env: $a, outputs: $o}}'
}
plain='{"out":{"path":"x"}}'
{
  recipe b etc '{}' "$plain"
  recipe b zed-1.0 '{"pname":"zed","version":"1.0"}' "$plain"
  recipe b zed-1.1 '{"pname":"zed","version":"1.1"}' "$plain"
  recipe b source '{}' '{"out":{"hash":"sha256-x"}}'
  recipe b system-path '{}' "$plain"
  recipe b my-script '{}' "$plain"
} | jq -s add >"$store/recipes"
host() { # file, path...
  local file=$1; shift
  printf '%s\n' "$@" >"$store/$file"
}
host old.drv "$(p a etc.drv)" "$(p a zed-1.0.drv)" "$(p a system-path.drv)" "$(p a builder.sh)"
p a zed-1.0.drv >"$store/$(basename "$(p a system-path.drv)").refs"
p b zed-1.0.drv >"$store/$(basename "$(p b system-path.drv)").refs"
host config.drv "$(p b etc.drv)" "$(p b zed-1.0.drv)" "$(p b system-path.drv)"
host version.drv "$(p a etc.drv)" "$(p b zed-1.1.drv)" "$(p a system-path.drv)"
host download.drv "$(p a etc.drv)" "$(p a zed-1.0.drv)" "$(p b source.drv)" "$(p a system-path.drv)"
new_programs() { PATH="$store/bin:$PATH" STORE="$store" bash "$dir/new-programs.sh" old.drv "$1"; }
expect "the same host brings nothing new" "" "$(new_programs old.drv)"
expect "a rebuilt package in the same version is not new" "" "$(new_programs config.drv)"
expect "another version is new" "zed-1.1" "$(new_programs version.drv)"
expect "a new download is new" "source (download)" "$(new_programs download.drv)"
host script.drv "$(p a etc.drv)" "$(p a zed-1.0.drv)" "$(p b my-script.drv)" "$(p c system-path.drv)"
recipe c system-path '{}' "$plain" | jq -s --slurpfile r "$store/recipes" '$r[0] + .[0]' >"$store/r" && mv "$store/r" "$store/recipes"
{ p a zed-1.0.drv; p b my-script.drv; } >"$store/$(basename "$(p c system-path.drv)").refs"
expect "an installed script without a version is new" "my-script (installed)" "$(new_programs script.drv)"
if new_programs missing.drv >/dev/null 2>&1; then echo "FAIL a missing recipe must fail" >&2; exit 1; fi
echo "ok   a missing recipe fails"

jobs() { # check=drv...
  local job; for job in "$@"; do jq -nc --arg a "${job%=*}" --arg d "${job#*=}" '{attr: $a, drvPath: $d}'; done
}
jobs system-a=old.drv system-b=old.drv system-d=old.drv >"$store/base"
echo '{"attr":"system-e","error":"boom"}' >>"$store/base"
jobs feature-x=x.drv system-a=config.drv system-b=version.drv system-c=old.drv system-d=missing.drv system-e=old.drv >"$store/head"
defer() {
  PATH="$store/bin:$PATH" STORE="$store" GITHUB_STEP_SUMMARY="$store/summary" \
    bash "$dir/defer-hosts.sh" "$store/head" "$store/base" 2>/dev/null
}
expect "only the host without new programs is left for main" \
  '["feature-x","system-b","system-c","system-d","system-e"]' \
  "$(defer <<<'["feature-x","system-a","system-b","system-c","system-d","system-e"]')"
expect "the summary names the reasons" "- **system-a**: left for main, no new programs or versions
- **system-b**: built, new: zed-1.1" "$(grep -E 'system-[ab]' "$store/summary")"
expect "nothing but a deferred host leaves nothing to run" '[]' "$(defer <<<'["system-a"]')"

dry=$(mktemp -d)
trap 'rm -rf "$dry" "$store"' EXIT
hash=$(printf 'a%.0s' {1..32})
cat >"$dry/lmms" <<EOF
this derivation will be built:
  /nix/store/$hash-lmms-with-ladspa.drv
these 2 paths will be fetched (10.0 MiB download, 40.0 MiB unpacked):
  /nix/store/$hash-lmms-1.3
EOF
cat >"$dry/zed" <<EOF
this path will be fetched (1.0 MiB download, 4.0 MiB unpacked):
  /nix/store/$hash-zed
EOF
expect "on-demand report" "- **lmms**: 10.0 MiB download, 40.0 MiB unpacked; built locally: lmms-with-ladspa
- **zed**: 1.0 MiB download, 4.0 MiB unpacked; built locally: nothing" "$(bash "$dir/on-demand-report.sh" "$dry")"

printf '%s\n' '3221225472 zed-1.2' '1048576 small-1' >"$dry/new"
printf '%s\n' '1073741824 zed-1.1' '1073741824 blender-5' '1048576 small-1' >"$dry/old"
expect "host size without a base" "**3.0 GiB** (nothing to compare with)" "$(bash "$dir/host-size.sh" "$dry/new")"
expect "host size against a base" "**3.0 GiB**, +1024 MiB against the target branch
- blender: -1024 MiB
- zed: +2048 MiB" "$(bash "$dir/host-size.sh" "$dry/new" "$dry/old")"

unchanged() { # store path, release JSON
  if bash "$dir/iso-unchanged.sh" "$1" <<<"$2"; then echo same; else echo publish; fi
}
# shellcheck disable=SC2016 # Markdown backticks
release='{"body":"Commit: abc\nImage: `/nix/store/x-iso`\n","assets":[{"name":"nixos.iso"},{"name":"checksums.txt"}]}'
expect "same ISO" same "$(unchanged /nix/store/x-iso "$release")"
expect "another ISO" publish "$(unchanged /nix/store/y-iso "$release")"
expect "a path that only starts the same" publish "$(unchanged /nix/store/x "$release")"
expect "release without its file" publish "$(unchanged /nix/store/x-iso "${release/nixos.iso/nixos.iso.new}")"
expect "no release yet" publish "$(unchanged /nix/store/x-iso '{"body":"","assets":[]}')"

# A stand-in for GitHub: the release is a directory, an asset's id is its name.
mkdir "$dry/bin" "$dry/release"
cat >"$dry/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cd "$RELEASE"
last="${*: -1}"
case "$*" in
  "release view"*) ;;
  "release upload"*)
    [ -z "${FAIL_UPLOAD:-}" ] || exit 1
    for f in "$@"; do case "$f" in *.new) cp -L "$f" . ;; esac; done ;;
  "release edit"*) cp "$last" ../notes ;;
  "api -X DELETE"*) rm "$(basename "$last")" ;;
  "api -X PATCH"*) mv "$(basename "$4")" "${last#name=}" ;;
  "api "*) for f in *; do printf '%s\t%s\n' "$f" "$f"; done ;;
esac
EOF
chmod +x "$dry/bin/gh"
publish() {
  echo new >"$dry/image.iso"
  PATH="$dry/bin:$PATH" RELEASE="$dry/release" GITHUB_REPOSITORY=o/r \
    bash "$dir/publish-iso.sh" "$dry/image.iso" /nix/store/x-iso abc >/dev/null 2>&1
}
echo old >"$dry/release/nixos.iso"
echo old >"$dry/release/nixos.iso.part-aa"
if FAIL_UPLOAD=1 publish; then echo "FAIL a failed upload must fail" >&2; exit 1; fi
expect "a failed upload keeps the old ISO" old "$(cat "$dry/release/nixos.iso")"
publish
expect "publishing replaces everything" "checksums.txt nixos.iso" "$(cd "$dry/release" && echo *)"
expect "the new ISO is served" new "$(cat "$dry/release/nixos.iso")"
expect "its checksum matches" "nixos.iso: OK" "$(cd "$dry/release" && sha256sum -c checksums.txt)"
expect "the next run recognises it" same "$(unchanged /nix/store/x-iso \
  "$(jq -n --rawfile body "$dry/notes" '{body: $body, assets: [{name: "nixos.iso"}, {name: "checksums.txt"}]}')")"

job_error() { printf '%s\n' "$@" | sed 's/^/2026-12-28T13:10:39.9908298Z /' | bash "$dir/job-error.sh"; }
expect "an evaluation error is the last one nix prints" "error: 'noctalia-shell' has been removed" \
  "$(job_error "error:" "       … while evaluating the attribute 'drvPath'" "       error: 'noctalia-shell' has been removed" \
    "##[error]Process completed with exit code 1.")"
expect "a failed VM test shows its assertion" "AssertionError: t3code is 637 MB" \
  "$(job_error "error: Cannot build '/nix/store/$hash-vm-test-run-feature-t3code.drv'." "       Reason: builder failed with exit code 1." \
    "       Last 25 log lines:" "       > AssertionError: t3code is 637 MB" "##[error]Process completed with exit code 1.")"
expect "a failed build names the package that broke, not what needed it" "Cannot build affine-0.26.7" \
  "$(job_error "affine> Compiling error: x" "error: Cannot build '/nix/store/$hash-affine-0.26.7.drv'." \
    "error: Cannot build '/nix/store/$hash-system-path.drv'.")"
expect "a build over the time limit says so" "The action 'Run' has timed out after 120 minutes." \
  "$(job_error "error: some noise" "##[error]The action 'Run' has timed out after 120 minutes.")"
expect "a killed job says so" "no error message in the log" "$(job_error "building 'x'")"

# shellcheck disable=SC2016 # Markdown backticks
failed='- **host (desktopNixos)**: `error: gone`'
expect "status of one failed job" "host (desktopNixos): error: gone" "$(bash "$dir/status-line.sh" <<<"$failed")"
expect "status of two failed jobs" "host (desktopNixos): error: gone (+1 more)" "$(bash "$dir/status-line.sh" <<<"$failed
$failed")"
expect "a host comes before the plan" "host (desktopNixos): error: gone (+1 more)" "$(bash "$dir/status-line.sh" <<<"- **plan**: \`error: gone\`
$failed")"
long=$(bash "$dir/status-line.sh" <<<"${failed/gone/$(printf 'x%.0s' {1..300})}
$failed")
expect "a long error still fits a status" "140 (+1 more)" "${#long} ${long: -9}"
expect "a red run without failed jobs" "Failed, see the run" "$(bash "$dir/status-line.sh" </dev/null)"

# The tracking issue, against a stand-in for GitHub that keeps one issue.
cat >"$dry/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "$1 $2" in
  "api repos/o/r/issues"*) if [ -e "$ISSUE" ]; then echo 7; fi ;;
  "issue create") printf '%s\n' "$@" >"$ISSUE.args"; echo create >>"$CALLS"; touch "$ISSUE" ;;
  "issue comment") echo "comment $3" >>"$CALLS" ;;
  "issue close") echo "close $3" >>"$CALLS"; rm "$ISSUE" ;;
esac
EOF
track() {
  : >"$dry/calls"
  PATH="$dry/bin:$PATH" ISSUE="$dry/issue" CALLS="$dry/calls" GITHUB_REPOSITORY=o/r \
    bash "$dir/update-issue.sh" "$1" "$dry/new" "${@:2}" >/dev/null
  paste -sd ' ' "$dry/calls"
}
expect "a green update with no issue does nothing" "" "$(track success)"
expect "the first failure opens an issue" create "$(track failure)"
expect "the second failure updates it" "comment 7" "$(track failure)"
expect "a green update closes it" "close 7" "$(track success)"
expect "a failure after that opens a new one" create "$(track failure)"
expect "it has its labels" "--label=bug --label=dependencies" "$(grep label "$dry/issue.args" | paste -sd ' ')"
rm "$dry/issue"
expect "a broken main opens an issue of its own" create "$(track failure 'main is broken' bug)"
expect "with its own title and label" "main is broken --label=bug" "$(grep -E 'label|broken' "$dry/issue.args" | paste -sd ' ')"
