#!/usr/bin/env bash
# Behaviour of `pull`, against throwaway repositories with local remotes. Run by
# the feature test and by the sandbox; by hand it needs `pull` and `git` on PATH.
#
# Remotes that have to be slow, broken or curious go through git's ext::
# transport: git talks to `remote-stub`, which misbehaves on purpose and then
# execs the real git-upload-pack.
# shellcheck disable=SC2016,SC2329
fail=0
ok() { echo "ok: $1"; }
bad() {
    echo "fail: $1" >&2
    fail=1
}
expect() { # expect <description> <command...>
    local what=$1
    shift
    if "$@"; then ok "$what"; else bad "$what"; fi
}

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export TERM=xterm TMPDIR="$root/tmp" STUB="$root/stub" GIT_CONFIG_GLOBAL="$root/gitconfig"
mkdir -p "$TMPDIR" "$STUB"
cat >"$GIT_CONFIG_GLOBAL" <<'CONFIG'
[user]
	name = Test User
	email = test@example.test
[init]
	defaultBranch = main
[protocol "ext"]
	allow = always
[advice]
	diverging = false
CONFIG

cat >"$root/remote-stub" <<'STUBEOF'
#!/usr/bin/env bash
# remote-stub <behaviour> <service> <repository>
case $1 in
slow) sleep 1 ;;
dead)
    echo "stub: no such host" >&2
    exit 1
    ;;
hang)
    echo $$ >>"$STUB/hanging"
    exec sleep 300
    ;;
# Answers only once 8 connections are open at the same time.
together)
    touch "$STUB/together.$$"
    for _ in $(seq 200); do
        [ "$(find "$STUB" -name 'together.*' | wc -l)" -ge 8 ] && break
        sleep 0.1
    done
    [ "$(find "$STUB" -name 'together.*' | wc -l)" -ge 8 ] || exit 1
    ;;
# Writes down how many connections were open.
count)
    mkdir "$STUB/open.$$"
    find "$STUB" -name 'open.*' | wc -l >>"$STUB/counts"
    sleep 0.3
    rmdir "$STUB/open.$$"
    ;;
# What ssh does with a passphrase: askpass when forced to, else the terminal.
ask)
    if [ "$SSH_ASKPASS_REQUIRE" = force ]; then
        answer=$("$SSH_ASKPASS" "Passphrase: ") || exit 1
    else
        read -r -p "Passphrase: " answer </dev/tty 2>/dev/tty || exit 1
    fi
    [ "$answer" = sesame ] || exit 1
    ;;
# An sshd over its MaxStartups: the first connection is dropped.
busy)
    if mkdir "$STUB/dropped" 2>/dev/null; then
        echo "kex_exchange_identification: Connection closed by remote host" >&2
        exit 1
    fi
    ;;
esac
exec "$2" "$3"
STUBEOF
chmod +x "$root/remote-stub"

# One history for every remote: the clones start one commit behind.
git init -q "$root/seed"
echo one >"$root/seed/file"
git -C "$root/seed" add file
git -C "$root/seed" commit -qm one
echo two >"$root/seed/file"
git -C "$root/seed" commit -qam two

repo() { # repo <directory> [behaviour]: a clone that is one commit behind
    local dir=$1 remote
    remote="$root/remotes/$PWD/$dir.git"
    mkdir -p "$(dirname "$remote")"
    git clone -q --bare "$root/seed" "$remote"
    git clone -q "$remote" "$dir"
    git -C "$dir" reset -q --hard HEAD~1
    git -C "$dir" update-ref refs/remotes/origin/main HEAD
    [ -z "$2" ] || git -C "$dir" remote set-url origin "ext::$root/remote-stub $2 %S $remote"
}
scene() { # scene <name>: an empty directory to pull in
    mkdir -p "$root/scenes/$1"
    cd "$root/scenes/$1" || exit 1
    echo "== $1"
}
updated() { [ "$(cat "$1/file")" = two ]; }
nothing_left() { [ -z "$(ls -A "$TMPDIR")" ]; }
summary_of() { sed -n '/=== Summary/,$p' "$1"; }

# ── order, format, exit code ───────────────────────────────────────────────────
scene order
repo a slow
repo b
repo c dead
repo d
echo mine >d/file
repo e
git -C e commit -q --allow-empty -m mine
repo f
git -C f update-ref -d refs/remotes/origin/main
repo "g h"
mkdir not-a-repo
pull >"$root/out" 2>"$root/err"
expect "a failing repository makes the exit code 1" [ $? = 1 ]
grep -a -e '^Processing' -e '^=== ' -e '✓' -e '✗' -e 'repositories:' "$root/out" |
    sed 's/\x1b\[[0-9]*m//g' >"$root/lines"
expect "repositories and summary come in directory order" diff - "$root/lines" <<'LINES'
Processing repository: a/
Processing repository: b/
Processing repository: c/
Processing repository: d/
Processing repository: e/
Processing repository: f/
Processing repository: g h/
=== Summary ===
Successfully pulled changes in 3 repositories:
  ✓ a/
  ✓ b/
  ✓ g h/
ERROR: Failed to pull changes in 4 repositories:
  ✗ c/
  ✗ d/
  ✗ e/
  ✗ f/
LINES
expect "the slow repository is updated" updated a
expect "a directory name with a space works" updated "g h"
expect "uncommitted changes survive" grep -qx mine d/file
expect "git's complaints stay on stderr" grep -q "stub: no such host" "$root/err"
expect "and off stdout" eval '! grep -q "stub: no such host" "$root/out"'
pull >"$root/both" 2>&1
expect "a repository's output follows its own heading" \
    eval 'sed -n "/repository: c/,/repository: d/p" "$root/both" | grep -q "stub: no such host"'
expect "no temporary files stay" nothing_left

scene all-good
repo a
repo b
pull >/dev/null 2>&1
expect "all repositories updated: exit code 0" [ $? = 0 ]

scene empty
pull >"$root/out" 2>&1
expect "no repositories: exit code 0" [ $? = 0 ]

# ── one failing among many ─────────────────────────────────────────────────────
scene many
for i in $(seq 10 49); do
    if [ "$i" = 30 ]; then repo r30 dead; else repo "r$i"; fi
done
pull >"$root/out" 2>&1
expect "one of 40 fails: exit code 1" [ $? = 1 ]
expect "the other 39 are counted" grep -q "changes in 39 repositories" "$root/out"
expect "and only that one is listed" [ "$(grep -a '✗' "$root/out" | grep -ac r30/)" = 1 ]
expect "all 39 are updated" [ "$(grep -lx two r*/file | wc -l)" = 39 ]

# ── parallel, within bounds ────────────────────────────────────────────────────
scene together
for i in 1 2 3 4 5 6 7 8; do repo "r$i" together; done
expect "8 remotes are contacted at the same time" eval 'pull >/dev/null 2>&1'

scene bounded
for i in $(seq 10 39); do repo "r$i" count; done
pull >/dev/null 2>&1
expect "never more than 16 connections" [ "$(sort -n "$STUB/counts" | tail -1)" -le 16 ]

# ── two directories, one git store ─────────────────────────────────────────────
scene shared
for i in 1 2 3 4 5 6; do
    repo "r$i" slow
    ln -s "r$i" "r$i-link"
done
expect "directories sharing one repository do not fight over locks" \
    eval 'pull >"$root/out" 2>&1 || { cat "$root/out"; false; }'
expect "all 12 are reported" grep -q "changes in 12 repositories" "$root/out"

# ── prompts ────────────────────────────────────────────────────────────────────
scene prompts
repo a ask
repo b ask
repo c
# One question at a time: the second answer comes after the second question.
expect "prompts reach the terminal, one after another" \
    eval '(sleep 3; echo sesame; sleep 3; echo sesame; sleep 1) | script -qec pull /dev/null >"$root/out"'
expect "both were asked once" [ "$(grep -ao 'Passphrase: ' "$root/out" | wc -l)" = 2 ]
expect "and are updated" eval 'updated a && updated b && updated c'
expect "the diffstat keeps its colours on a terminal" \
    eval 'sed -n "/repository: c/,\$p" "$root/out" | grep -aq "$(printf "\\033\\[32m+")"'

scene no-terminal
repo a ask
repo b
setsid -w pull >"$root/out" 2>&1 </dev/null
expect "without a terminal a prompt is a failure, not a hang" [ $? = 1 ]
expect "the others are updated" updated b

# ── a server that drops connections ────────────────────────────────────────────
scene busy
for i in 1 2 3 4; do repo "r$i" busy; done
expect "a connection dropped by a busy sshd is tried again" eval 'pull >"$root/out" 2>&1'

# ── one ssh server ─────────────────────────────────────────────────────────────
# Stands in for ssh: asks once per run about an unknown host key, writes down how
# many connections were open and how many broke off at the question.
cat >"$root/fake-ssh" <<'SSHEOF'
#!/usr/bin/env bash
[ "$1" = -G ] && exit 1
if [ ! -e "$STUB/known" ]; then
    if [ "$SSH_ASKPASS_REQUIRE" = force ]; then
        answer=$("$SSH_ASKPASS" "Continue connecting (yes/no)? ")
    else
        read -r -p "Continue connecting (yes/no)? " answer </dev/tty 2>/dev/tty
    fi
    [ "$answer" = yes ] || { echo x >>"$STUB/broken-off"; exit 255; }
    touch "$STUB/known"
fi
mkdir "$STUB/ssh.$$"
find "$STUB" -name 'ssh.*' | wc -l >>"$STUB/ssh-counts"
sleep 0.3
rmdir "$STUB/ssh.$$"
exec sh -c "${!#}"
SSHEOF
chmod +x "$root/fake-ssh"
export GIT_SSH="$root/fake-ssh"
over_ssh() { # over_ssh <directory>: a repo whose remote is on host.example
    repo "$1"
    git -C "$1" remote set-url origin "git@host.example:$root/remotes/$PWD/$1.git"
}

scene ssh-server
touch "$STUB/known"
for i in $(seq 10 29); do over_ssh "r$i"; done
expect "20 repositories on one ssh server" eval 'pull >"$root/out" 2>&1 || { cat "$root/out"; false; }'
expect "the first login goes alone" [ "$(head -1 "$STUB/ssh-counts")" = 1 ]
expect "and never more than 8 at once, but several" \
    eval 'max=$(sort -n "$STUB/ssh-counts" | tail -1); [ "$max" -le 8 ] && [ "$max" -gt 2 ]'

scene ssh-question
rm "$STUB/known"
for i in 1 2 3 4 5 6; do over_ssh "r$i"; done
expect "an unknown host key is asked about on the terminal" \
    eval '(sleep 3; echo yes; sleep 4) | script -qec pull /dev/null >"$root/out"'
expect "one login broke off at the question, not all" [ "$(wc -l <"$STUB/broken-off")" = 1 ]
expect "it was asked once" [ "$(grep -ao 'Continue connecting' "$root/out" | wc -l)" = 1 ]
unset GIT_SSH

# ── interruption ───────────────────────────────────────────────────────────────
for signal in INT TERM HUP; do
    scene "interrupt-$signal"
    rm -f "$STUB/hanging"
    repo a hang
    repo b hang
    repo c
    timeout -s "$signal" 4 pull >"$root/out" 2>&1
    sleep 1
    expect "SIG$signal: both remotes were being contacted" [ "$(wc -l <"$STUB/hanging")" = 2 ]
    expect "SIG$signal: no process survives" \
        eval '! xargs -n1 kill -0 <"$STUB/hanging" 2>/dev/null'
    expect "SIG$signal: no lock or temporary file stays" \
        eval 'nothing_left && [ -z "$(find . -name "*.lock")" ]'
    expect "SIG$signal: no summary is printed" [ -z "$(summary_of "$root/out")" ]
done

scene closed-pipe
: >"$STUB/hanging"
repo a
repo b slow
repo c hang
# --default-signal: whoever runs this check may ignore SIGPIPE.
env --default-signal=PIPE pull 2>"$root/err" | (sleep 0.5 && head -1 >/dev/null)
sleep 1
expect "a closed pipe leaves nothing running" \
    eval '[ -s "$STUB/hanging" ] && ! kill -0 "$(cat "$STUB/hanging")" 2>/dev/null'
expect "and no temporary files" nothing_left

exit $fail
