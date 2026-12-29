#!/usr/bin/env bash
# Behaviour of `pull` and `gitHttpsToSsh`, against throwaway repositories with
# local remotes. Run by the feature test and by the sandbox; by hand it needs
# both commands and `git` on PATH.
#
# The remotes claim to be on github.com. `fake-ssh` stands in for ssh: it does
# what the file <remote>.mode says and then runs git-upload-pack here.
# shellcheck disable=SC2016,SC2034,SC2329
fail=0
expect() { # expect <description> <shell condition>
    if eval "$2"; then echo "ok: $1"; else
        echo "fail: $1" >&2
        fail=1
    fi
}

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export STUB="$root/stub" GIT_CONFIG_GLOBAL="$root/gitconfig" GIT_SSH="$root/fake-ssh" GIT_SSH_VARIANT=ssh
mkdir "$STUB"
git config --global user.name "Test User"
git config --global user.email test@example.test
git config --global init.defaultBranch main

cat >"$GIT_SSH" <<'STUBEOF'
#!/usr/bin/env bash
command=${!#}
remote=${command#*\'}
case $(cat "${remote%\'}.mode") in
dead)
    echo "stub: no such host" >&2
    exit 255
    ;;
hang)
    echo $$ >>"$STUB/hanging"
    exec sleep 300
    ;;
together) # answers once 8 connections are open at the same time
    touch "$STUB/together.$$"
    for _ in $(seq 100); do
        [ "$(find "$STUB" -name 'together.*' | wc -l)" -ge 8 ] && break
        sleep 0.1
    done
    [ "$(find "$STUB" -name 'together.*' | wc -l)" -ge 8 ] || exit 1
    ;;
count) # writes down how many connections are open
    mkdir "$STUB/open.$$"
    find "$STUB" -name 'open.*' | wc -l >>"$STUB/counts"
    sleep 0.3
    rmdir "$STUB/open.$$"
    ;;
ask) # askpass if ssh is told to use it, else the terminal
    if [ "$SSH_ASKPASS_REQUIRE" = force ]; then
        answer=$("$SSH_ASKPASS" "Passphrase: ") || exit 255
    else
        read -r -p "Passphrase: " answer </dev/tty 2>/dev/tty || exit 255
    fi
    [ "$answer" = sesame ] || exit 255
    ;;
esac
exec sh -c "$command"
STUBEOF
chmod +x "$GIT_SSH"

git init -q "$root/seed"
for text in one two; do
    echo $text >"$root/seed/file"
    git -C "$root/seed" add file
    git -C "$root/seed" commit -qm $text
done
repo() { # repo <directory> [mode]: a clone that is one commit behind
    local remote="$root/remotes/$PWD/$1"
    mkdir -p "$(dirname "$remote")"
    git clone -q --bare "$root/seed" "$remote"
    echo "$2" >"$remote.mode"
    git clone -q "$remote" "$1"
    git -C "$1" reset -q --hard HEAD~1
    git -C "$1" update-ref refs/remotes/origin/main HEAD
    git -C "$1" remote set-url origin "git@github.com:$remote"
}
scene() {
    mkdir "$root/$1"
    cd "$root/$1" || exit 1
}
updated() { [ "$(cat "$1/file")" = two ]; }

scene mixed
repo a
repo b dead
repo c
echo mine >c/file
repo d
git -C d commit -q --allow-empty -m mine
repo e
git -C e update-ref -d refs/remotes/origin/main
repo "f g"
mkdir not-a-repo
pull >"$root/out" 2>"$root/err"
expect "a failing repository makes the exit code 1" "[ $? = 1 ]"
grep -a -e '^Processing' -e '^=== ' -e '✓' -e '✗' -e 'repositories:' "$root/out" |
    sed 's/\x1b\[[0-9]*m//g' >"$root/lines"
expect "repositories and summary come in directory order" 'diff - "$root/lines"' <<'LINES'
Processing repository: a/
Processing repository: b/
Processing repository: c/
Processing repository: d/
Processing repository: e/
Processing repository: f g/
=== Summary ===
Successfully pulled changes in 3 repositories:
  ✓ a/
  ✓ e/
  ✓ f g/
ERROR: Failed to pull changes in 3 repositories:
  ✗ b/
  ✗ c/
  ✗ d/
LINES
expect "the good ones are updated" 'updated a && updated e && updated "f g"'
expect "uncommitted changes survive" 'grep -qx mine c/file'
expect "a dead remote is reported once" '[ "$(grep -c "stub: no such host" "$root/err")" = 1 ]'
expect "the reflog names the pull" 'git -C a reflog -1 | grep -q "pull --ff-only origin main: Fast-forward"'

# Issue 92: only the default branch moves, whatever it is called and whatever is
# checked out; what cannot be pulled at all is skipped, not failed.
scene branches
at() { git -C "$1" rev-parse -q --verify "$2"; }
repo feature
git -C feature switch -qc feature
repo dirty
git -C dirty switch -qc feature
echo mine >dirty/file
repo detached
git -C detached switch -q --detach
repo ahead # unpushed commits on main, looked at from another branch
git -C ahead merge -q --ff-only "$(at "$root/seed" HEAD)"
git -C ahead commit -q --allow-empty -m mine
ahead=$(at ahead main)
git -C ahead switch -qc feature
repo master
git -C "$root/remotes/$PWD/master" branch -m main master
git -C master branch -m main master
git -C master update-ref -d refs/remotes/origin/main
git -C master symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
repo renamed # the remote went from main to master after the clone
git -C "$root/remotes/$PWD/renamed" branch -m main master
git -C renamed branch -m main master
repo busy # its main is checked out in another worktree
git -C busy switch -qc feature
git -C busy worktree add -q "$PWD/worktree" main
git init -q no-remote
old=$(at feature feature)
new=$(at "$root/seed" HEAD)
pull >"$root/out" 2>&1
expect "only the repository with a busy main fails" '[ $? = 1 ] && grep -q "in 1 repositories" "$root/out"'
expect "a feature branch stays where it was" '[ "$(at feature feature)" = "$old" ]'
expect "and checked out" '[ "$(git -C feature branch --show-current)" = feature ]'
expect "while main is updated" '[ "$(at feature main)" = "$new" ]'
expect "also under uncommitted changes, which survive" 'grep -qx mine dirty/file && [ "$(at dirty main)" = "$new" ]'
expect "a detached HEAD stays, main is updated" '[ "$(at detached HEAD)" = "$old" ] && [ "$(at detached main)" = "$new" ]'
expect "unpushed commits on main survive" '[ "$(at ahead main)" = "$ahead" ]'
expect "a master repository is updated" 'updated master && [ "$(at master master)" = "$new" ]'
expect "so is one renamed to master" 'updated renamed'
expect "a main checked out in a worktree is left alone" '[ "$(at busy main)" = "$old" ] && [ -z "$(git -C worktree status --porcelain)" ]'
expect "no remote: skipped with the reason" 'grep -q "no-remote/.*no remote" "$root/out"'
expect "a worktree: skipped with the reason" 'grep -q "worktree/.*a git worktree" "$root/out"'

scene skipped
repo a
git init -q no-remote
git -C a worktree add -q "$PWD/worktree" -b other
expect "skipped repositories do not fail" 'pull >/dev/null 2>&1 && updated a'

scene many
for i in $(seq 10 49); do repo "r$i"; done
echo dead >"$root/remotes/$PWD/r30.mode"
pull >"$root/out" 2>&1
expect "one of 40 fails: exit code 1" "[ $? = 1 ]"
expect "the other 39 are updated" '[ "$(grep -lx two r*/file | wc -l)" = 39 ]'

scene together
for i in 1 2 3 4 5 6 7 8; do repo "r$i" together; done
expect "remotes are contacted at the same time" 'pull >/dev/null 2>&1'

scene bounded
for i in $(seq 10 49); do repo "r$i" count; done
expect "all succeed: exit code 0" 'pull >/dev/null 2>&1'
expect "never more than 20 connections" '[ "$(sort -n "$STUB/counts" | tail -1)" -le 20 ]'
expect "one connection per repository" '[ "$(wc -l <"$STUB/counts")" = 40 ]'

scene shared
for i in 1 2 3; do
    repo "r$i"
    ln -s "r$i" "r$i-link"
done
expect "two directories, one repository: no fight over locks" 'pull >/dev/null 2>&1'

scene prompts
repo a ask
repo b ask
repo c
expect "prompts reach the terminal, one after another" \
    '(sleep 3; echo sesame; sleep 3; echo sesame; sleep 1) | script -qec pull /dev/null >"$root/out"'
expect "each was asked once" '[ "$(grep -ao "Passphrase: " "$root/out" | wc -l)" = 2 ]'
expect "and all are updated" 'updated a && updated b && updated c'

scene interrupt
repo a
repo b hang
repo c hang
timeout -s INT 4 pull >/dev/null 2>&1
sleep 1
expect "repositories before a hanging one are updated" 'updated a'
expect "both hanging remotes were contacted" '[ "$(wc -l <"$STUB/hanging")" = 2 ]'
expect "Ctrl-C leaves no process" '! xargs -n1 kill -0 <"$STUB/hanging" 2>/dev/null'
expect "and no lock" '[ -z "$(find . -name "*.lock")" ]'

# Issue 82
scene ssh
git init -q .
while read -r name url _; do git remote add "$name" "$url"; done <<'REMOTES'
plain https://github.com/u/r.git
subgroup https://gitlab.com/group/sub/r.git
user https://user@github.com/u/r.git
token https://user:token@github.com/u/r.git
port https://git.example.test:8443/u/r.git
scp git@github.com:u/r.git
ssh ssh://git@github.com/u/r.git
REMOTES
gitHttpsToSsh >"$root/out" 2>&1
for name in plain subgroup user token port scp ssh; do echo "$name $(git remote get-url $name)"; done >"$root/lines"
expect "https remotes become ssh, the rest is left alone" 'diff - "$root/lines"' <<'LINES'
plain git@github.com:u/r.git
subgroup git@gitlab.com:group/sub/r.git
user git@github.com:u/r.git
token git@github.com:u/r.git
port https://git.example.test:8443/u/r.git
scp git@github.com:u/r.git
ssh ssh://git@github.com/u/r.git
LINES
expect "each is reported once" '[ "$(grep -c "^Updated" "$root/out")" = 4 ] && [ "$(grep -c "^Updated token" "$root/out")" = 1 ]'
expect "without credentials" '! grep -E "user@|user:|:token" "$root/out"'

exit $fail
