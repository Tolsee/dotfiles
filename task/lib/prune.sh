# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across task/lib files
# herdr-task: Pruning merged task worktrees.
# Sourced by task/bin/herdr-task, in the order it lists; not run on its own.

# tsv_field <tsv> <key> <n>: field n of the first line whose first field equals key, literally.
tsv_field() {
    awk -F'\t' -v key="$2" -v n="$3" '$1 == key { print $n; exit }' <<<"$1"
}

# prune_verdict <worktree> <branch> <prunable>: set the caller's verdict to "remove: why" or
# "keep: why". Reads repo_root, default_branch, merged_heads and open_heads from the caller.
prune_verdict() {
    local wt_path=$1 branch=$2 prunable=$3 pr_state head_sha merged_sha
    verdict=""
    if [[ "$prunable" == true ]]; then
        verdict="remove: directory gone"
    elif [[ -z "$branch" ]]; then
        verdict="keep: detached HEAD"
    elif [[ -n "$(git -C "$wt_path" status --porcelain 2>/dev/null)" ]]; then
        verdict="keep: uncommitted changes"
    elif [[ -n "$(tsv_field "$open_heads" "$branch" 2)" ]]; then
        verdict="keep: open PR $(tsv_field "$open_heads" "$branch" 2)"
    elif git -C "$repo_root" merge-base --is-ancestor "$branch" "origin/$default_branch" 2>/dev/null; then
        # A branch only ever created, never committed to, is "in" the base too: its task has
        # just started. Done means history of its own (reflog) or a PR merged at its tip.
        head_sha=$(git -C "$repo_root" rev-parse "$branch" 2>/dev/null || true)
        if [[ -n "$head_sha" && "$(tsv_field "$merged_heads" "$branch" 2)" == "$head_sha" ]] \
            || (( $(git -C "$repo_root" reflog show --format=%H "refs/heads/$branch" 2>/dev/null | wc -l) > 1 )); then
            verdict="remove: merged into $default_branch"
        else
            verdict="keep: no commits yet"
        fi
    else
        # A merged PR only proves the commit it merged; the branch may have moved on.
        head_sha=$(git -C "$repo_root" rev-parse "$branch" 2>/dev/null || true)
        merged_sha=$(tsv_field "$merged_heads" "$branch" 2)
        if [[ -z "$merged_sha" ]]; then
            # Older than the bulk lists reach: ask about this branch alone.
            pr_state=$(cd "$repo_root" && gh pr list --head "$branch" --state all --limit 1 --json state,number,headRefOid --jq '.[0] | "\(.state) #\(.number) \(.headRefOid)"' 2>/dev/null || true)
            case "$pr_state" in
                MERGED*) merged_sha=${pr_state##* } ;;
                OPEN*) verdict="keep: open PR $(cut -d' ' -f2 <<<"$pr_state")" ;;
                CLOSED*) verdict="keep: PR $(cut -d' ' -f2 <<<"$pr_state") closed unmerged" ;;
                *) verdict="keep: unmerged, no PR" ;;
            esac
        fi
        if [[ -n "$merged_sha" ]]; then
            if [[ "$merged_sha" == "$head_sha" ]]; then
                verdict="remove: PR merged"
            else
                verdict="keep: commits after the merged PR"
            fi
        fi
    fi
}

cmd_prune() {
    local project worktrees repo_root default_branch merged_heads open_heads
    local -a remove_paths remove_workspaces remove_branches
    project=${1:-$(pick_project)} || exit 0
    project=$(cd "$project" && pwd -P)
    server_running || die "herdr server is not running; start herdr first"
    tidy_caches

    worktrees=$("$herdr_bin" worktree list --cwd "$project")
    repo_root=$(jq -r '.result.source.repo_root' <<<"$worktrees")
    git -C "$repo_root" fetch --prune --quiet origin || note "fetch failed, using local refs"
    default_branch=$(default_branch_of "$repo_root")
    merged_heads="" open_heads=""
    if command -v gh >/dev/null 2>&1; then
        merged_heads=$(cd "$repo_root" && gh pr list --state merged --limit 300 --json headRefName,headRefOid --jq '.[] | "\(.headRefName)\t\(.headRefOid)"' 2>/dev/null || true)
        open_heads=$(cd "$repo_root" && gh pr list --state open --limit 300 --json headRefName,number --jq '.[] | "\(.headRefName)\t#\(.number)"' 2>/dev/null || true)
    fi

    printf '%-56s %s\n' "WORKTREE" "VERDICT"
    # "-" stands in for empty fields: read collapses consecutive tabs otherwise.
    while IFS=$'\t' read -r wt_path branch workspace_id prunable; do
        local short verdict
        [[ "$branch" == "-" ]] && branch=""
        [[ "$workspace_id" == "-" ]] && workspace_id=""
        short=${wt_path/#$HOME/\~}
        prune_verdict "$wt_path" "$branch" "$prunable"
        printf '%-56s %s\n' "$short" "$verdict"
        if [[ "$verdict" == remove:* ]]; then
            remove_paths+=("$wt_path")
            remove_workspaces+=("$workspace_id")
            remove_branches+=("$branch")
        fi
    done < <(jq -r '.result.worktrees[] | select(.is_linked_worktree) | [.path, (.branch // "-"), (.open_workspace_id // "-"), (.is_prunable | tostring)] | @tsv' <<<"$worktrees")

    if [[ ${#remove_paths[@]} -eq 0 ]]; then
        note "nothing to remove"
        return
    fi
    printf '\nRemove %d worktree(s)? Branches are kept. [y/N] ' "${#remove_paths[@]}"
    read -r answer
    [[ "$answer" == [yY] ]] || { note "aborted"; return; }

    local i open_count
    for i in "${!remove_paths[@]}"; do
        # The bulk lists are capped and gh may have failed: re-check each branch before deleting.
        if [[ -n "${remove_branches[$i]}" ]] && command -v gh >/dev/null 2>&1; then
            open_count=$(cd "$repo_root" && gh pr list --head "${remove_branches[$i]}" --state open --limit 1 --json number --jq 'length' 2>/dev/null) || open_count=""
            if [[ "$open_count" != 0 ]]; then
                note "kept ${remove_paths[$i]}: open PR or GitHub lookup failed"
                continue
            fi
        fi
        if [[ -n "${remove_workspaces[$i]}" ]]; then
            if "$herdr_bin" worktree remove --workspace "${remove_workspaces[$i]}" >/dev/null; then
                note "removed ${remove_paths[$i]} (workspace ${remove_workspaces[$i]})"
            else
                note "herdr could not remove ${remove_paths[$i]}; close its workspace and retry"
                continue
            fi
        elif [[ -d "${remove_paths[$i]}" ]]; then
            git -C "$repo_root" worktree remove "${remove_paths[$i]}" && note "removed ${remove_paths[$i]}" || continue
        fi
        rm -f "$(pr_cache_file "${remove_paths[$i]}" "${remove_branches[$i]}")"
    done
    git -C "$repo_root" worktree prune
    note "done"
}

# prune-worktree <path>: the worktree-cleanup plugin's entry point when a workspace closes.
# Applies prune's rules to that one worktree and removes it without asking; anything not
# clearly merged is kept. Also stops the Codex plugin brokers left running for it.
cmd_prune_worktree() {
    local wt_path=$1 repo_root default_branch merged_heads="" open_heads="" branch verdict
    # A `herdr worktree remove` that closed the workspace may still be deleting the checkout.
    sleep 2
    [[ -d "$wt_path" ]] || { note "already gone: $wt_path"; return; }
    wt_path=$(cd "$wt_path" && pwd -P)
    repo_root=$(git -C "$wt_path" worktree list --porcelain | sed -n '1s/^worktree //p')
    [[ -n "$repo_root" && "$repo_root" != "$wt_path" ]] || { note "not a linked worktree: $wt_path"; return; }
    stop_codex_brokers "$wt_path"

    branch=$(git -C "$wt_path" symbolic-ref --short -q HEAD || true)
    git -C "$repo_root" fetch --prune --quiet origin || note "fetch failed, using local refs"
    default_branch=$(default_branch_of "$repo_root")
    # Nobody confirms this removal, so an open PR we failed to look up keeps the worktree.
    if [[ -n "$branch" ]]; then
        open_heads=$(cd "$repo_root" && gh pr list --head "$branch" --state open --json headRefName,number --jq '.[] | "\(.headRefName)\t#\(.number)"' 2>/dev/null) ||
            { note "$wt_path: keep: GitHub lookup failed"; return 0; }
    fi
    prune_verdict "$wt_path" "$branch" false
    note "$wt_path: $verdict"
    [[ "$verdict" == remove:* ]] || return 0
    git -C "$repo_root" worktree remove "$wt_path" || return 0
    note "removed $wt_path (branch kept)"
    rm -f "$(pr_cache_file "$wt_path" "$branch")"
    git -C "$repo_root" worktree prune
}
