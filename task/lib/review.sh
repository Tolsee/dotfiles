# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across task/lib files
# herdr-task: review (prefix+y) and ship (prefix+u), for the Herdr TUI and Rex alike (mux.sh).
# Sourced by task/bin/herdr-task, in the order it lists; not run on its own.

# Reviewer panes per workspace, so a second review does not stack more splits, and ship never
# mistakes a reviewer for the task's agent.
review_state_dir="${XDG_CACHE_HOME:-$HOME/.cache}/herdr-task/reviews"

# review_key <workspace>: its reviewer record; Rex session ids carry a colon.
review_key() { printf '%s/%s%s' "$review_state_dir" "$([[ "$mux" == rex ]] && echo rex-)" "$(tr -c 'A-Za-z0-9._-' '_' <<<"$1" | sed 's/_$//')"; }

# live_reviewers <workspace>: reviewer panes recorded for the workspace that still exist.
live_reviewers() {
    local state p
    state=$(review_key "$1")
    [[ -f "$state" ]] || return 0
    while read -r p; do
        [[ -n "$p" ]] && mux_alive "$p" && printf '%s\n' "$p"
    done < "$state"
    return 0
}

# load_task <pane>: mux_load_pane, then sets repo, branch and base for the pane's task branch.
load_task() {
    mux_load_pane "$1"
    repo=$(git -C "$pane_cwd" rev-parse --show-toplevel 2>/dev/null) || fail "pane $1 is not in a git repository"
    branch=$(git -C "$repo" symbolic-ref --short -q HEAD) || fail "detached HEAD in $repo; check out the task branch"
    if [[ -z "${base:-}" ]]; then
        base=$(default_branch_of "$repo")
    fi
    [[ "$branch" != "$base" ]] || fail "$(basename "$repo") is on $base; run this from a task branch"
}

cmd_review() {
    local with=${HERDR_TASK_REVIEWERS:-both} base="" pane=""
    while [[ $# -gt 0 ]]; do
        case $1 in
            --with) with=$2; shift 2 ;;
            --base) base=$2; shift 2 ;;
            --pane) pane=$2; shift 2 ;;
            *) fail "unknown option: $1" ;;
        esac
    done
    case $with in codex|claude|both) ;; *) fail "--with takes codex, claude or both" ;; esac
    mux_ready
    pane=$(mux_target "$pane") || fail "no focused pane"
    local pane_ws pane_cwd repo branch t_id t_url
    load_task "$pane"

    [[ -z "$(live_reviewers "$pane_ws")" ]] \
        || fail "reviewers for this workspace are still open; close them (prefix+x) for a fresh review"
    git -C "$repo" fetch --quiet origin "$base" 2>/dev/null || note "fetch failed, reviewing against the local origin/$base"
    if git -C "$repo" diff --quiet "origin/$base...HEAD" 2>/dev/null && [[ -z "$(git -C "$repo" status --porcelain)" ]]; then
        fail "$branch has no changes against origin/$base"
    fi

    local prompt suffix claude_pane="" codex_pane="" below=$pane dir=right
    mux_ticket "$pane_ws" "$repo" "$branch"
    prompt="Review branch $branch against origin/$base as a reviewer, not its author: read git diff origin/$base...HEAD and any uncommitted changes${t_url:+, and check them against $t_url}. Do not edit, commit or push anything. Report findings ranked by severity (bugs and regressions, risky behavior changes, missing tests, then nits), each with file:line, and end with one line: ready to ship or not."
    suffix=$(slugify "${pane_ws#w}")
    suffix=${suffix:0:20}
    mkdir -p "$review_state_dir"
    : > "$(review_key "$pane_ws")"
    # Claude right of the task pane, Codex below Claude (or right of the task with Codex alone).
    if [[ "$with" != codex ]]; then
        claude_pane=$(mux_agent_beside "$pane" right "$repo" "rv-claude-$suffix" claude "$prompt" review) \
            || fail "could not split pane $pane"
        printf '%s\n' "$claude_pane" >> "$(review_key "$pane_ws")"
        below=$claude_pane dir=down
    fi
    if [[ "$with" != claude ]]; then
        if [[ -x "$HOME/.codex-review/codex-review" ]]; then
            # Runs in the pane's shell, so ~ expands there.
            # shellcheck disable=SC2088
            codex_pane=$(mux_run_beside "$below" "$dir" "$repo" "codex review" \
                "~/.codex-review/codex-review --wait --base $(printf %q "origin/$base") --scope branch" "Codex review done") \
                || fail "could not split pane $below"
        else
            codex_pane=$(mux_agent_beside "$below" "$dir" "$repo" "rv-codex-$suffix" codex "$prompt" review) \
                || fail "could not split pane $below"
        fi
        printf '%s\n' "$codex_pane" >> "$(review_key "$pane_ws")"
    fi
    say "review of $branch started ($with)"
}

# task_agent <pane> <workspace>: the agent to ship with, as a pane id: the given pane when it
# hosts an agent, else the first other agent in the workspace. Reviewers never count.
task_agent() {
    local reviewers p
    reviewers=$(live_reviewers "$2")
    for p in "$1" $(mux_panes "$2"); do
        grep -qxF "$p" <<<"$reviewers" && continue
        if mux_is_agent "$p"; then
            printf '%s\n' "$p"
            return
        fi
    done
}

cmd_ship() {
    local pane=""
    while [[ $# -gt 0 ]]; do
        case $1 in
            --pane) pane=$2; shift 2 ;;
            *) fail "unknown option: $1" ;;
        esac
    done
    mux_ready
    pane=$(mux_target "$pane") || fail "no focused pane"
    local pane_ws pane_cwd repo branch base="" agent err t_id t_url
    load_task "$pane"

    agent=$(task_agent "$pane" "$pane_ws")
    if [[ -n "$agent" ]]; then
        # The agent already knows how (AGENTS.md, Pull Requests); this only says "now".
        if err=$(mux_prompt "$agent" "Ship this task now: follow the Pull Requests rules in AGENTS.md (local Codex review unless this PR already had one for the current logic, push, open or update the PR with the ticket id, then babysit it to merge-ready). If anything is unfinished or failing, stop and tell me instead."); then
            say "asked the task agent to ship $branch"
        elif [[ "$err" == blocked ]]; then
            fail "the task agent is waiting for you; answer it, then ship again"
        else
            fail "could not prompt the task agent: $err"
        fi
        return 0
    fi

    # No agent here: do the mechanical part only, as a draft for a human to finish.
    [[ -z "$(git -C "$repo" status --porcelain)" ]] || fail "uncommitted changes in $branch; commit them first"
    git -C "$repo" push --quiet -u origin HEAD 2>/dev/null || fail "git push failed for $branch"
    command -v gh >/dev/null 2>&1 || fail "pushed $branch; gh is required to open the PR"
    local pr title body
    if pr=$(cd "$repo" && gh pr view "$branch" --json url --jq .url 2>/dev/null) && [[ -n "$pr" ]]; then
        say "pushed $branch to $pr"
    else
        mux_ticket "$pane_ws" "$repo" "$branch"
        title=$(git -C "$repo" log --reverse --format=%s "origin/$base..HEAD" | head -n1)
        title=${title:-$branch}
        [[ -n "$t_id" && "$title" != *"$t_id"* ]] && title="$t_id: $title"
        body="${t_url:+$t_url

}## Changes

$(git -C "$repo" log --reverse --format='- %s' "origin/$base..HEAD")"
        pr=$(cd "$repo" && gh pr create --draft --base "$base" --head "$branch" --title "$title" --body "$body" 2>/dev/null | tail -n1) \
            || fail "pushed $branch; gh pr create failed"
        say "opened draft PR $pr"
    fi
    # Only feeds the prefix+o picker.
    mux_pr_opened "$pane" "$pr"
}
