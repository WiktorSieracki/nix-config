#!/bin/bash

# This script recursively pulls the latest changes from the 'main' branch
# for all Git repositories in the current directory.
# It searches for directories containing a .git folder and performs a git pull
# for each repository found.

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
# failed gets a plain `git pull`, which prints the error or asks the question.
ahead=20
next=0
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
# submodules or an unfinished merge are left to `git pull`, which handles those.
fetch_early() {
    local git=(git --git-dir="$1/.git" --work-tree="$PWD/$1")
    local servers='^(https://|(ssh://)?git@(github|gitlab)\.com[:/])'
    export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=false SSH_ASKPASS=false SSH_ASKPASS_REQUIRE=force

    [[ $("${git[@]}" remote get-url origin 2>/dev/null) =~ $servers ]] &&
        [ ! -e "$1/.gitmodules" ] && [ ! -e "$1/.git/MERGE_HEAD" ] &&
        "${git[@]}" rev-parse --verify origin/main >/dev/null 2>&1 &&
        # Background jobs ignore Ctrl-C unless told otherwise
        env --default-signal=INT,QUIT "${git[@]}" fetch origin main 2>&1 </dev/null &&
        printf '\0'
}

# Counter for successful and failed pulls
success_count=0
failed_count=0

# Arrays to store repository names
declare -a successful_repos=()
declare -a failed_repos=()

# Iterate through all directories
for dir in */; do
    if [ ! -d "$dir" ]; then
        continue
    fi

    if [ -d "$dir/.git" ]; then
        echo -e "\nProcessing repository: $dir"

        while [ $next -lt ${#repos[@]} ] && [ $next -lt $((success_count + failed_count + ahead)) ]; do
            exec {fd}< <(fetch_early "${repos[next]}")
            early_fetch[${repos[next]}]=$fd
            ((next++))
        done

        # What `git pull` does after its fetch, if there was an early one
        update=(pull --ff-only origin main)
        fd=${early_fetch[$dir]}
        if [ -n "$fd" ]; then
            if IFS= read -r -d '' -u "$fd" fetch_output; then
                printf '%s' "$fetch_output" >&2
                update=(merge --ff-only FETCH_HEAD)
            fi
            exec {fd}<&-
        fi

        # Check if the repository has any remote
        if ! git --git-dir="$dir/.git" --work-tree="$PWD/$dir" remote -v > /dev/null 2>&1; then
            print_error "No remote configured for $dir"
            failed_repos+=("$dir")
            ((failed_count++))
            continue
        fi

        # Check if 'main' branch exists
        if ! git --git-dir="$dir/.git" --work-tree="$PWD/$dir" rev-parse --verify origin/main >/dev/null 2>&1; then
            print_error "Branch 'main' not found in $dir. Please verify the default branch name."
            failed_repos+=("$dir")
            ((failed_count++))
            continue
        fi

        # First try with --ff-only (safest option)
        if GIT_REFLOG_ACTION="pull --ff-only origin main" \
            git --git-dir="$dir/.git" --work-tree="$PWD/$dir" "${update[@]}"; then
            print_success "Successfully pulled latest changes for $dir"
            successful_repos+=("$dir")
            ((success_count++))
        else
            # If ff-only fails, notify the user about divergent branches
            print_warning "Could not fast-forward $dir. You may have local changes."
            print_warning "Options for $dir:"
            print_warning "1. Merge changes:    cd $dir && git pull --no-ff origin main"
            print_warning "2. Rebase changes:   cd $dir && git pull --rebase origin main"
            print_warning "3. Override local:   cd $dir && git fetch origin main && git reset --hard origin/main"
            failed_repos+=("$dir")
            ((failed_count++))
        fi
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

if [ $failed_count -gt 0 ]; then
    echo ""
    print_error "Failed to pull changes in $failed_count repositories:"
    for repo in "${failed_repos[@]}"; do
        echo -e "\e[31m  ✗\e[0m $repo"
    done
fi

# Exit with failure if any repository failed to update
[ $failed_count -gt 0 ] && exit 1 || exit 0