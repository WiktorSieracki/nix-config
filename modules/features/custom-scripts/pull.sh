#!/bin/bash

# This script pulls the latest changes from the 'main' branch for all Git
# repositories in the current directory: every directory that contains a .git
# folder gets a git pull.
#
# The pulls run in parallel, but what is printed looks like one after another:
# each repository's output is held back until its turn comes.

# How many pulls run at once. One ordinary ssh server gets fewer, see enter_host.
max_jobs=${PULL_JOBS:-16}
[[ $max_jobs =~ ^[1-9][0-9]*$ ]] || max_jobs=16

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

# Pull one repository; fails if it could not be updated
pull_repo() { # pull_repo <dir> [<git remote -v>, if the caller already has it]
    local dir=$1

    # Check if the repository has any remote
    if [ -z "$2" ] && ! git --git-dir="$dir/.git" --work-tree="$PWD/$dir" remote -v > /dev/null 2>&1; then
        print_error "No remote configured for $dir"
        return 1
    fi

    # Check if 'main' branch exists
    if ! git --git-dir="$dir/.git" --work-tree="$PWD/$dir" rev-parse --verify origin/main >/dev/null 2>&1; then
        print_error "Branch 'main' not found in $dir. Please verify the default branch name."
        return 1
    fi

    # First try with --ff-only (safest option)
    if git --git-dir="$dir/.git" --work-tree="$PWD/$dir" pull --ff-only origin main; then
        print_success "Successfully pulled latest changes for $dir"
    else
        # If ff-only fails, notify the user about divergent branches
        print_warning "Could not fast-forward $dir. You may have local changes."
        print_warning "Options for $dir:"
        print_warning "1. Merge changes:    cd $dir && git pull --no-ff origin main"
        print_warning "2. Rebase changes:   cd $dir && git pull --rebase origin main"
        print_warning "3. Override local:   cd $dir && git fetch origin main && git reset --hard origin/main"
        return 1
    fi
}

# cat, without starting a process
print_file() {
    local text
    IFS= read -r -d '' text < "$1"
    printf '%s' "$text"
}

# Set $host to the ssh server origin is on, or to nothing
find_host() { # find_host <git remote -v>
    local url=""
    host=""
    [[ $'\n'$1 =~ $'\norigin\t'([^$'\n']*)' (fetch)' ]] && url=${BASH_REMATCH[1]}
    case $url in
        ssh://* | git+ssh://* | ssh+git://*) host=${url#*://} host=${host%%/*} ;;
        *://* | *::* | /* | .*) return ;;
        *:*) host=${url%%:*} ;;
    esac
    if [[ $host == */* ]]; then host=""; else host=${host##*@}; fi
}

# Wait until a job may connect to its ssh server; fails if ssh is known to ask
# something there. OpenSSH counts what 16 jobs would do to it: from 10 pending
# logins on it drops some at random (MaxStartups 10:30:100), and an address
# whose logins break off, as they do at a refused prompt, is locked out for a
# while (PerSourcePenalties). So one job goes first to see if there is a prompt,
# then 8 at once. GitHub and GitLab.com do not run OpenSSH.
enter_host() { # enter_host <host> <index>
    host_file="$tmp/host.$1" slot="" first=""
    case $1 in
        "") return ;;
        github.com | ssh.github.com:443 | gitlab.com) ;;
        *)
            exec {slot}> "$host_file.$(($2 % 8))"
            flock "$slot"
            exec {first}> "$host_file.first"
            flock "$first"
            [ -e "$host_file.open" ] && flock -u "$first"
            ;;
    esac
    [ ! -e "$host_file.asks" ]
}

# Let the next job in. Unlocks by hand: a `git maintenance` that stays behind
# still has the files open.
leave_host() { # leave_host <host> <reason to pull again>
    [ -n "$1" ] || return
    if [ "$2" = prompt ]; then : > "$host_file.asks"; else : > "$host_file.open"; fi
    [ -z "$slot" ] || { flock -u "$first"; flock -u "$slot"; exec {first}>&- {slot}>&-; }
}

# A background job: pull_in_background <index> <dir> [<index> <dir>...], one
# after another. Leaves the output in $tmp/<index>.out (and .err), and in
# $tmp/<index>.result the exit code or why the main process has to do it again:
#   prompt  git or ssh wanted to ask something. Jobs cannot share the terminal,
#           so their askpass only takes a note and refuses.
#   busy    the ssh server dropped the connection before the login.
pull_in_background() {
    local index dir remotes host result again=""

    export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS="$tmp/askpass"
    export SSH_ASKPASS="$tmp/askpass" SSH_ASKPASS_REQUIRE=force

    while [ $# -gt 0 ]; do
        index=$1 dir=$2
        shift 2
        remotes=$(git --git-dir="$dir/.git" --work-tree="$PWD/$dir" remote -v 2> /dev/null)
        find_host "$remotes"
        if [ -n "$again" ]; then
            :
        elif ! enter_host "$host" "$index"; then
            again=prompt
            leave_host "$host" "$again"
        else
            export PULL_PROMPTED="$tmp/$index.prompted"
            if [ -n "$one_stream" ]; then
                pull_repo "$dir" "$remotes" > "$tmp/$index.out" 2>&1
            else
                pull_repo "$dir" "$remotes" > "$tmp/$index.out" 2> "$tmp/$index.err"
            fi
            result=$?
            if [ $result -ne 0 ]; then
                if [ -e "$PULL_PROMPTED" ]; then
                    again=prompt
                elif grep -Eqs '^(kex_exchange_identification:|Connection (closed|reset) by) ' "$tmp/$index".{out,err}; then
                    again=busy
                fi
            fi
            leave_host "$host" "$again"
        fi
        echo "${again:-$result}" > "$tmp/$index.result"
    done
}

# Start background jobs until $max_jobs are running
start_jobs() {
    local index job
    while [ $running -lt "$max_jobs" ] && [ $next_job -lt ${#jobs[@]} ]; do
        job=()
        for index in ${jobs[next_job]}; do
            job+=("$index" "${repos[index]}")
        done
        # setsid: a process group that can be killed as a whole, and no terminal
        # that a stray prompt could grab.
        setsid "$BASH" -c 'pull_in_background "$@"' pull "${job[@]}" < /dev/null &
        ((next_job++, running++))
    done
}

# Stop the jobs, which do not get the terminal's signals, and remove their files
clean_up() {
    local pid
    for pid in $(jobs -rp); do
        kill -TERM -- "-$pid" "$pid" 2> /dev/null
    done
    wait
    rm -rf "$tmp"
}

# Clean up, then die of the same signal, as the caller expects
stop_on() {
    trap '' INT TERM HUP PIPE
    clean_up
    trap - EXIT "$1"
    kill -s "$1" $$
}

echo "Starting to pull updates for all Git repositories..."

# Arrays to store repository names
declare -a repos=()
declare -a successful_repos=()
declare -a failed_repos=()

# Iterate through all directories
for dir in */; do
    [ -d "$dir/.git" ] && repos+=("$dir")
done

if [ ${#repos[@]} -gt 0 ]; then
    tmp=$(mktemp -d) || exit 1
    trap clean_up EXIT
    for signal in INT TERM HUP PIPE; do
        # shellcheck disable=SC2064
        trap "stop_on $signal" "$signal"
    done
    # shellcheck disable=SC2016
    printf '#!/bin/sh\n: > "$PULL_PROMPTED"\nexit 1\n' > "$tmp/askpass"
    chmod +x "$tmp/askpass"

    # Keep stdout and stderr apart only if they go to different places; in one
    # file their lines stay in the order they were written.
    one_stream=""
    [ /dev/fd/1 -ef /dev/fd/2 ] && one_stream=1

    # On a terminal git colours its output and fits it to the width. It now
    # writes to a file, so tell it what a pager would.
    if [ -t 1 ]; then
        { columns=$(stty size 2> /dev/null); } <&1
        columns=${columns#* }
        [ "${columns:-0}" -gt 0 ] && export COLUMNS="$columns"
        export GIT_PAGER_IN_USE=true
    fi

    export -f print_error print_success print_warning pull_repo
    export -f find_host enter_host leave_host pull_in_background
    export tmp one_stream

    # Directories can share one repository (a symlink, git-new-workdir). Pulling
    # those at the same time would fail on git's locks, so they form one job.
    # Linked worktrees do not get here: their .git is a file.
    declare -A job_of=()
    declare -a jobs=()
    printf '%s.git/refs\0' "${repos[@]}" | xargs -0 realpath -mz -- > "$tmp/stores"
    mapfile -d '' -t stores < "$tmp/stores"
    for index in "${!repos[@]}"; do
        store=${stores[index]:-$index}
        if [ -n "${job_of[$store]}" ]; then
            jobs[${job_of[$store]}]+=" $index"
        else
            job_of[$store]=${#jobs[@]}
            jobs+=("$index")
        fi
    done
fi

running=0
next_job=0

for index in "${!repos[@]}"; do
    dir=${repos[index]}
    echo -e "\nProcessing repository: $dir"

    start_jobs
    while [ ! -s "$tmp/$index.result" ]; do
        # 127: no job left, so this one died without a result
        wait -n
        [ $? -eq 127 ] && [ $running -eq 0 ] && break
        ((running--))
        start_jobs
    done

    result=1
    [ -s "$tmp/$index.result" ] && read -r result < "$tmp/$index.result"
    case $result in
        prompt | busy)
            if [ "$result" = busy ]; then
                # Alone means alone
                wait
                running=0
            fi
            pull_repo "$dir"
            result=$?
            ;;
        *)
            print_file "$tmp/$index.out"
            [ -n "$one_stream" ] || print_file "$tmp/$index.err" >&2
            ;;
    esac

    if [ "$result" -eq 0 ]; then
        successful_repos+=("$dir")
    else
        failed_repos+=("$dir")
    fi
done

# Print summary
echo -e "\n=== Summary ==="
if [ ${#successful_repos[@]} -gt 0 ]; then
    print_success "Successfully pulled changes in ${#successful_repos[@]} repositories:"
    for repo in "${successful_repos[@]}"; do
        echo -e "\e[32m  ✓\e[0m $repo"
    done
fi

if [ ${#failed_repos[@]} -gt 0 ]; then
    echo ""
    print_error "Failed to pull changes in ${#failed_repos[@]} repositories:"
    for repo in "${failed_repos[@]}"; do
        echo -e "\e[31m  ✗\e[0m $repo"
    done
fi

# Exit with failure if any repository failed to update
[ ${#failed_repos[@]} -gt 0 ] && exit 1 || exit 0
