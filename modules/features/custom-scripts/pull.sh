#!/bin/bash

# Updates the default branch (main, master, ...) of every Git repository in the
# current directory, fast-forward only. If another branch is checked out, the
# checkout stays as it is and only the local default branch moves.

# Function to print error messages in red
print_error() {
    echo -e "\e[31mERROR: $1\e[0m"
}

# Function to print success messages in green
print_success() {
    echo -e "\e[32m$1\e[0m"
}

# Function to print warnings in yellow
print_warning() {
    echo -e "\e[33mWARNING: $1\e[0m"
}

echo "Starting to pull updates for all Git repositories..."

# Fetching is nearly all of the time, so it starts early, in the background, for
# the next repositories. That is only a head start: the loop below still goes
# through the repositories one by one, and one whose early fetch was skipped or
# failed gets a plain `git fetch`, which prints the error or asks the question.
ahead=20
next=0
seen=0
declare -A early_fetch=()
declare -a repos=()
for dir in */; do
    [ -d "$dir/.git" ] && repos+=("$dir")
done
# No head start for a single repository, or if two directories lead to the same
# one (a symlink): fetching and merging there at once would fight over locks.
if [ ${#repos[@]} -lt 2 ] || [ -n "$(realpath -m -- "${repos[@]/%/.git/refs}" | sort | uniq -d)" ]; then
    repos=()
fi

# Fetch quietly and without questions; ends its output with a NUL on success.
# Only from servers known to cope with many logins at once. Repositories with
# submodules are left to the loop: those are fetched too, from anywhere.
fetch_early() {
    local git=(git --git-dir="$1/.git" --work-tree="$PWD/$1")
    local servers='^(https://|(ssh://)?git@(github|gitlab)\.com[:/])'
    export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=false SSH_ASKPASS=false SSH_ASKPASS_REQUIRE=force

    [[ $("${git[@]}" remote get-url origin 2>/dev/null) =~ $servers ]] &&
        [ ! -e "$1/.gitmodules" ] &&
        # Background jobs ignore Ctrl-C unless told otherwise
        env --default-signal=INT,QUIT "${git[@]}" fetch --prune origin 2>&1 </dev/null &&
        printf '\0'
}

# git in the repository of this round. Not `git -C`: that would fall back to a
# repository further up if $dir/.git is broken.
repo_git() {
    git --git-dir="$dir/.git" --work-tree="$PWD/$dir" "$@"
}

# The default branch as of the last fetch. Fails if origin/HEAD is not set, or
# names a branch that is gone.
default_branch() {
    local ref
    ref=$(repo_git symbolic-ref -q refs/remotes/origin/HEAD) &&
        repo_git rev-parse -q --verify "$ref" >/dev/null &&
        echo "${ref#refs/remotes/origin/}"
}

# Fast-forward the local default branch $1 to origin
update_branch() {
    local origin="refs/remotes/origin/$1" head
    head=$(repo_git symbolic-ref -q HEAD)
    if [ "$head" = "refs/heads/$1" ]; then
        GIT_REFLOG_ACTION="pull --ff-only origin $1" repo_git merge --ff-only "$origin"
    elif ! repo_git rev-parse -q --verify "refs/heads/$1" >/dev/null ||
        repo_git merge-base --is-ancestor "$origin" "refs/heads/$1"; then
        echo "Nothing to update: no local $1, or it has everything already."
    else
        # Unlike update-ref, a fetch refuses anything but a fast-forward, and a
        # branch that another worktree has checked out.
        repo_git fetch --no-write-fetch-head --no-tags --no-prune "$PWD/$dir/.git" "$origin:refs/heads/$1"
    fi
}

skip() { # skip <reason>
    print_warning "Skipped $dir: $1"
    skipped_repos+=("$dir ($1)")
}

fail() {
    failed_repos+=("$dir")
    ((failed_count++))
}

# Counter for successful and failed pulls
success_count=0
failed_count=0

# Arrays to store repository names
declare -a successful_repos=()
declare -a failed_repos=()
declare -a skipped_repos=()

# Iterate through all directories
for dir in */; do
    if [ ! -d "$dir" ]; then
        continue
    fi

    if [ -d "$dir/.git" ]; then
        echo -e "\nProcessing repository: $dir"

        while [ $next -lt ${#repos[@]} ] && [ $next -lt $((seen + ahead)) ]; do
            exec {fd}< <(fetch_early "${repos[next]}")
            early_fetch[${repos[next]}]=$fd
            ((next++))
        done

        ((seen++))

        fetched=
        fd=${early_fetch[$dir]}
        if [ -n "$fd" ]; then
            if IFS= read -r -d '' -u "$fd" fetch_output; then
                printf '%s' "$fetch_output" >&2
                fetched=1
            fi
            exec {fd}<&-
        fi

        if ! repo_git remote get-url origin >/dev/null 2>&1; then
            if [ -z "$(repo_git remote)" ]; then
                skip "no remote"
            else
                skip "no remote called origin"
            fi
            continue
        fi

        if [ -z "$fetched" ] && ! repo_git fetch --prune origin; then
            print_error "Could not fetch $dir"
            fail
            continue
        fi

        # Ask the remote only if the clone does not know
        if ! branch=$(default_branch) &&
            ! { repo_git remote set-head origin --auto && branch=$(default_branch); }; then
            print_error "Could not find out the default branch of $dir"
            fail
            continue
        fi

        if update_branch "$branch"; then
            print_success "Successfully pulled latest changes for $dir"
            successful_repos+=("$dir")
            ((success_count++))
        else
            print_warning "Could not fast-forward $branch in $dir. You may have local changes."
            print_warning "Options for $dir, with $branch checked out:"
            print_warning "1. Merge changes:    cd $dir && git pull --no-ff origin $branch"
            print_warning "2. Rebase changes:   cd $dir && git pull --rebase origin $branch"
            print_warning "3. Override local:   cd $dir && git fetch origin $branch && git reset --hard origin/$branch"
            fail
        fi
    elif [ -f "$dir/.git" ]; then
        # A .git file points to the repository this directory belongs to
        case $(<"$dir/.git") in
        */worktrees/*) skip "a git worktree" ;;
        */modules/*) skip "a git submodule" ;;
        *) skip "its .git directory is somewhere else" ;;
        esac
    fi
done

# Print summary
echo -e "\n=== Summary ==="
if [ $success_count -gt 0 ]; then
    print_success "Successfully pulled changes in $success_count repositories:"
    for repo in "${successful_repos[@]}"; do
        echo -e "\e[32m  ✓\e[0m $repo"
    done
fi

if [ ${#skipped_repos[@]} -gt 0 ]; then
    echo ""
    print_warning "Skipped ${#skipped_repos[@]} directories:"
    for repo in "${skipped_repos[@]}"; do
        echo -e "\e[33m  -\e[0m $repo"
    done
fi

if [ $failed_count -gt 0 ]; then
    echo ""
    print_error "Failed to pull changes in $failed_count repositories:"
    for repo in "${failed_repos[@]}"; do
        echo -e "\e[31m  ✗\e[0m $repo"
    done
fi

# Exit with failure if any repository failed to update
[ $failed_count -gt 0 ] && exit 1 || exit 0
