# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across task/lib files
# herdr-task: Repositories and branches: PR lookups, origin, env files, the agent starter, base branches.
# Sourced by task/bin/herdr-task, in the order it lists; not run on its own.

# Gitignored env files the worktree needs that git does not carry over.
# pr_resolve: after parse_ticket on a PR link, sets branch to the PR's head (pr-<n> for a fork's,
# which is not on origin), pr_fork and pr_title, from gh.
pr_resolve() {
    local j
    command -v gh >/dev/null 2>&1 || die "gh is required to open a pull request"
    j=$(GH_NO_UPDATE_NOTIFIER=1 gh pr view "$pr_url" --json headRefName,title,isCrossRepository 2>/dev/null) \
        || die "gh pr view $pr_url failed (gh auth status?)"
    pr_title=$(jq -r .title <<<"$j")
    pr_fork=$(jq -r .isCrossRepository <<<"$j")
    if [[ "$pr_fork" == true ]]; then branch="pr-$pr_number"; else branch=$(jq -r .headRefName <<<"$j"); fi
}

# pr_fetch <repo>: a fork's head into its local pr-<n> branch, tracking the PR as gh pr checkout
# does; kept as it is once fetched (it may hold review commits). Same-repo heads come from origin.
pr_fetch() {
    [[ "$pr_fork" == true ]] || return 0
    git -C "$1" show-ref -q --verify "refs/heads/$branch" && return 0
    git -C "$1" fetch -q origin "pull/$pr_number/head:$branch" >&2 || die "git fetch of $pr_url failed"
    git -C "$1" config "branch.$branch.remote" origin
    git -C "$1" config "branch.$branch.merge" "refs/pull/$pr_number/head"
}

# origin_slug <dir>: owner/name of the checkout's GitHub origin, lowercased; empty otherwise.
origin_slug() {
    local remote
    remote=$(git -C "$1" remote get-url origin 2>/dev/null) || return 0
    [[ "$remote" == *github.com[:/]* ]] || return 0
    remote=${remote%.git}
    printf '%s' "${remote#*github.com[:/]}" | tr '[:upper:]' '[:lower:]'
}

# pr_check_repo <dir>: fail unless the checkout is the PR's repository; another one would make
# the PR's branch from the wrong code, or fetch another repository's PR of that number.
pr_check_repo() {
    local slug want
    slug=$(origin_slug "$1") want=$(printf '%s' "$pr_slug" | tr '[:upper:]' '[:lower:]')
    [[ "$slug" == "$want" ]] || die "$pr_url is in $pr_slug, but $1's origin is ${slug:-not on GitHub}; clone it under HERDR_TASK_PROJECT_ROOTS"
}

# repo_for_slug <owner/name>: the checkout under the project roots whose origin is that repo.
repo_for_slug() {
    local -a roots=()
    local dir want
    [[ -n "$project_roots" ]] || return 0
    want=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    IFS=: read -r -a roots <<<"$project_roots"
    while read -r dir; do
        if [[ "$(origin_slug "$dir")" == "$want" ]]; then
            printf '%s\n' "$dir"
            return 0
        fi
    done < <(find "${roots[@]}" -mindepth 2 -maxdepth 2 -name .git 2>/dev/null | sed 's#/\.git$##' | sort)
}

copy_env_files() {
    local source_root=$1 target_root=$2 file
    git -C "$source_root" ls-files --others --ignored --exclude-standard -- '.env' '.env.*' 'app/.env' 'app/.env.*' 2>/dev/null \
        | while read -r file; do
            [[ -f "$source_root/$file" && ! -e "$target_root/$file" ]] || continue
            mkdir -p "$target_root/$(dirname "$file")"
            cp "$source_root/$file" "$target_root/$file"
            note "copied $file"
        done
}

# start_agent <name> <kind> <pane> <prompt> [label]: label is appended to the sidebar agent
# name ("review" for reviewers).
start_agent() {
    local agent_name=$1 agent=$2 root_pane=$3 prompt=$4 label=${5:-} started=false
    # The new pane's shell takes a moment to become an available agent target.
    local err=""
    for _ in $(seq 1 20); do
        if err=$("$herdr_bin" agent start "$agent_name" --kind "$agent" --pane "$root_pane" 2>&1 >/dev/null); then
            started=true
            break
        fi
        sleep 0.5
    done
    [[ "$started" == true ]] || note "agent start failed for pane $root_pane: ${err:-no output}"
    if [[ "$started" == true ]]; then
        "$herdr_bin" pane report-metadata "$root_pane" --source "$metadata_source" \
            --display-agent "$(agent_label "$agent")${label:+ $label}" >/dev/null 2>&1 || true
        if "$herdr_bin" agent prompt "$agent_name" "$prompt" >/dev/null; then
            note "started $agent as '$agent_name' with its first prompt"
        else
            note "started $agent as '$agent_name'; paste the prompt yourself"
        fi
    else
        note "could not start $agent in pane $root_pane; the workspace is ready anyway"
    fi
}

# default_branch_of <repo>: origin's default branch (main when origin names none).
default_branch_of() {
    local head
    head=$(git -C "$1" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)
    head=${head#origin/}
    printf '%s\n' "${head:-main}"
}

# new_branch_base <repo> <branch> [nofetch]: where a new task branch starts. Fetches origin
# first (best effort, unless nofetch); a branch published on origin starts from origin's copy,
# any other from origin's default branch, else HEAD (no origin).
new_branch_base() {
    local repo=$1 b=$2
    [[ "${3:-}" == nofetch ]] || git -C "$repo" fetch -q origin 2>/dev/null || true
    if git -C "$repo" show-ref -q --verify "refs/remotes/origin/$b"; then
        printf 'origin/%s\n' "$b"
    else
        git -C "$repo" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || echo HEAD
    fi
}
