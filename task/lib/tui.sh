# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across task/lib files
# herdr-task: The TUI's review, ship, open-file and retag flows.
# Sourced by task/bin/herdr-task, in the order it lists; not run on its own.

# Reviewer panes per workspace, so a second review does not stack more splits, and ship never
# mistakes a reviewer for the task's agent.
review_state_dir="${XDG_CACHE_HOME:-$HOME/.cache}/herdr-task/reviews"

# tidy_caches: drops what nothing reads any more, so the caches do not grow forever: PR answers
# untouched for two weeks (branches long gone), gh error files and refresh locks left by a killed
# refresh, reviewer records older than a day, and the Claude status line's per-transcript PR
# lists older than a week; detach.log keeps its last 500 lines. Run by prune and at startup.
tidy_caches() {
    local cache="${XDG_CACHE_HOME:-$HOME/.cache}/herdr-task" log
    if [[ -d "$pr_cache_dir" ]]; then
        find "$pr_cache_dir" -type f -name '*.json' -mtime +14 -exec rm -f {} + 2>/dev/null
        find "$pr_cache_dir" -type f -name '*.err' -mmin +60 -exec rm -f {} + 2>/dev/null
        find "$pr_cache_dir" -type d -name '*.lock' -mmin +60 -exec rmdir {} + 2>/dev/null
    fi
    [[ -d "$review_state_dir" ]] && find "$review_state_dir" -type f -mtime +1 -exec rm -f {} + 2>/dev/null
    [[ -d "$HOME/.claude/cache" ]] &&
        find "$HOME/.claude/cache" -maxdepth 1 -type f -name 'v2-transcript-prs-*' -mtime +7 -exec rm -f {} + 2>/dev/null
    log="$cache/detach.log"
    if [[ -f "$log" ]] && (( $(wc -l < "$log") > 1000 )); then
        tail -n 500 "$log" > "$log.$$" && mv "$log.$$" "$log"
    fi
    return 0
}

# live_reviewers <workspace>: reviewer panes recorded for the workspace that still exist.
live_reviewers() {
    local state="$review_state_dir/$1" p
    [[ -f "$state" ]] || return 0
    while read -r p; do
        [[ -n "$p" ]] && "$herdr_bin" pane get "$p" >/dev/null 2>&1 && printf '%s\n' "$p"
    done < "$state"
    return 0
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
    server_running || fail "herdr server is not running; start herdr first"
    pane=$(target_pane "$pane") || fail "no focused pane"
    local pane_ws pane_cwd repo branch
    load_task "$pane"

    if [[ -n "$(live_reviewers "$pane_ws")" ]]; then
        say "reviewers for this workspace are still open; close them (prefix+x) for a fresh review"
        return 0
    fi
    git -C "$repo" fetch --quiet origin "$base" 2>/dev/null || note "fetch failed, reviewing against the local origin/$base"
    if git -C "$repo" diff --quiet "origin/$base...HEAD" 2>/dev/null && [[ -z "$(git -C "$repo" status --porcelain)" ]]; then
        fail "$branch has no changes against origin/$base"
    fi

    local ticket prompt first claude_pane="" codex_pane="" suffix
    ticket=$(workspace_ticket_url "$pane_ws")
    prompt="Review branch $branch against origin/$base as a reviewer, not its author: read git diff origin/$base...HEAD and any uncommitted changes${ticket:+, and check them against $ticket}. Do not edit, commit or push anything. Report findings ranked by severity (bugs and regressions, risky behavior changes, missing tests, then nits), each with file:line, and end with one line: ready to ship or not."
    first=$(split_pane "$pane" right "$repo") || fail "could not split pane $pane"
    case $with in
        claude) claude_pane=$first ;;
        codex) codex_pane=$first ;;
        both)
            claude_pane=$first
            codex_pane=$(split_pane "$first" down "$repo") || fail "could not split pane $first"
            ;;
    esac
    mkdir -p "$review_state_dir"
    printf '%s\n' $claude_pane $codex_pane > "$review_state_dir/$pane_ws"
    suffix=$(slugify "${pane_ws#w}")

    if [[ -n "$codex_pane" ]]; then
        "$herdr_bin" pane rename "$codex_pane" "codex review" >/dev/null 2>&1 || true
        if [[ -x "$HOME/.codex-review/codex-review" ]]; then
            # Runs in the pane's shell (~ expands there); the notification marks the end of a
            # non-agent process.
            # shellcheck disable=SC2088
            "$herdr_bin" pane run "$codex_pane" "~/.codex-review/codex-review --wait --base $(printf %q "origin/$base") --scope branch; herdr notification show 'Codex review done' --body $(printf %q "$branch") --sound done" >/dev/null \
                || note "could not start the Codex review in pane $codex_pane"
        else
            start_agent "rv-codex-$suffix" codex "$codex_pane" "$prompt" review
        fi
    fi
    if [[ -n "$claude_pane" ]]; then
        "$herdr_bin" pane rename "$claude_pane" "claude review" >/dev/null 2>&1 || true
        start_agent "rv-claude-$suffix" claude "$claude_pane" "$prompt" review
    fi
    say "review of $branch started ($with)"
}

# task_agent <pane> <workspace>: the agent to ship with, as a pane id: the given pane when it
# hosts an agent, else the first other agent in the workspace. Reviewers never count.
task_agent() {
    local reviewers p
    reviewers=$(live_reviewers "$2")
    for p in "$1" $("$herdr_bin" pane list --workspace "$2" 2>/dev/null | jq -r '.result.panes[].pane_id'); do
        grep -qxF "$p" <<<"$reviewers" && continue
        if "$herdr_bin" agent get "$p" >/dev/null 2>&1; then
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
    server_running || fail "herdr server is not running; start herdr first"
    pane=$(target_pane "$pane") || fail "no focused pane"
    local pane_ws pane_cwd repo branch base="" agent err
    load_task "$pane"

    agent=$(task_agent "$pane" "$pane_ws")
    if [[ -n "$agent" ]]; then
        # The agent already knows how (AGENTS.md, Pull Requests); this only says "now".
        if err=$("$herdr_bin" agent prompt "$agent" "Ship this task now: follow the Pull Requests rules in AGENTS.md (local Codex review unless this PR already had one for the current logic, push, open or update the PR with the ticket id, then babysit it to merge-ready). If anything is unfinished or failing, stop and tell me instead." 2>&1 >/dev/null); then
            say "asked the task agent to ship $branch"
        elif [[ "$err" == *agent_blocked* ]]; then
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
    local pr ticket ticket_id title body
    if pr=$(cd "$repo" && gh pr view "$branch" --json url --jq .url 2>/dev/null) && [[ -n "$pr" ]]; then
        say "pushed $branch to $pr"
    else
        ticket=$(workspace_ticket_url "$pane_ws")
        ticket_id=$("$herdr_bin" workspace get "$pane_ws" 2>/dev/null | jq -r '.result.workspace.tokens.linear_id // empty' 2>/dev/null || true)
        title=$(git -C "$repo" log --reverse --format=%s "origin/$base..HEAD" | head -n1)
        title=${title:-$branch}
        [[ -n "$ticket_id" && "$title" != *"$ticket_id"* ]] && title="$ticket_id: $title"
        body="${ticket:+$ticket

}## Changes

$(git -C "$repo" log --reverse --format='- %s' "origin/$base..HEAD")"
        pr=$(cd "$repo" && gh pr create --draft --base "$base" --head "$branch" --title "$title" --body "$body" 2>/dev/null | tail -n1) \
            || fail "pushed $branch; gh pr create failed"
        say "opened draft PR $pr"
    fi
    # Only feeds the prefix+o picker. The sidebar's PR badge is herdr-github's ($prs), and pane
    # tokens are one map shared by every source, so `pr` (herdr-github's) is neither set nor
    # cleared here.
    "$herdr_bin" pane report-metadata "$pane" --source "$metadata_source" \
        --token "pr_url_1=$pr" >/dev/null 2>&1 || true
}

# open-file <file-url> [--pane PANE]: the task plugin's file:// link handler (Ctrl-click on a
# path an agent printed). Herdr opens only http(s) links itself.
cmd_open_file() {
    local url=${1:-} pane="" path line=""
    [[ -n "$url" ]] || fail "usage: herdr-task open-file <file-url> [--pane PANE]"
    shift
    while [[ $# -gt 0 ]]; do
        case $1 in
            --pane) pane=$2; shift 2 ;;
            *) fail "unknown option: $1" ;;
        esac
    done
    parse_file_url "$url"
    [[ -e "$path" ]] || fail "no such file: $path"
    pane=$(target_pane "$pane") || fail "no focused pane"
    local dir new
    if [[ -d "$path" ]]; then dir=$path; else dir=$(dirname "$path"); fi
    # Focused, unlike reviewer splits: the click asked to look at this file now.
    new=$("$herdr_bin" pane split "$pane" --direction right --cwd "$dir" --focus | jq -re '.result.pane.pane_id') \
        || fail "could not split pane $pane"
    "$herdr_bin" pane run "$new" "exec \${EDITOR:-nvim}${line:+ +$line} $(printf %q "$path")" >/dev/null \
        || fail "could not open $path"
}

# parse_file_url <url>: sets path and line. file:///p and file://host/p both give /p; the line
# comes from #L12, #12, or a trailing :12 (or :12:5) when the path without it exists.
parse_file_url() {
    path=${1#file://}
    path=/${path#*/}
    line=""
    case $path in
        *'#L'*) line=${path##*#L}; path=${path%%#L*} ;;
        *'#'*) line=${path##*#}; path=${path%%#*} ;;
    esac
    path=$(printf '%b' "${path//%/\\x}")
    # ERE has no lazy match, so strip a :col first, then the :line.
    if [[ ! -e "$path" && "$path" =~ ^(.+):([0-9]+):[0-9]+$ ]]; then
        path=${BASH_REMATCH[1]}
        line=${BASH_REMATCH[2]}
    elif [[ ! -e "$path" && "$path" =~ ^(.+):([0-9]+)$ ]]; then
        path=${BASH_REMATCH[1]}
        line=${BASH_REMATCH[2]}
    fi
    if [[ "$line" =~ ^[0-9]+ ]]; then line=${BASH_REMATCH[0]}; else line=""; fi
}

# retag [--startup] [--workspace W]: after a server restart Herdr brings back workspaces, panes
# and agent sessions but no metadata tokens, so report again what start, tag and the agent
# labels had: each task workspace's repo and ticket, and on its panes the ticket and the agent
# glyph label. Task workspaces are linked worktrees; plain checkouts are left alone. --startup
# also drops the Claude status line's "already reported" PR markers so it reports its PR links
# again, and forgets reviewer splits (a restart ends them). Safe to run any time.
cmd_retag() {
    local only="" startup=false agents ws dir
    while [[ $# -gt 0 ]]; do
        case $1 in
            --startup) startup=true; shift ;;
            --workspace) only=$2; shift 2 ;;
            *) die "unknown option: $1" ;;
        esac
    done
    server_running 2>/dev/null || return 0
    if [[ "$startup" == true ]]; then
        rm -f "$HOME/.claude/cache/v2-pane-pr-"* 2>/dev/null || true
        # Reviewer splits are recorded per workspace id; ids are reused after a restart, so a
        # new workspace could look "still reviewing" (prefix+y refuses).
        rm -f "${review_state_dir:?}"/* 2>/dev/null || true
        tidy_caches
    fi
    # Agent names (reviewers are rv-*); agents that have not resumed yet get theirs from the
    # pane.agent_detected hook.
    agents=$("$herdr_bin" agent list 2>/dev/null | jq -c '[.result.agents[]? | {pane_id, name}]' 2>/dev/null) || agents=""
    [[ -n "$agents" ]] || agents='[]'
    while IFS=$'\t' read -r ws dir; do
        [[ -n "$ws" && ( -z "$only" || "$ws" == "$only" ) ]] || continue
        retag_workspace "$ws" "$dir" "$agents"
    done < <("$herdr_bin" workspace list 2>/dev/null \
        | jq -r '.result.workspaces[]? | [.workspace_id, (.worktree.checkout_path // "")] | @tsv' 2>/dev/null)
}

# retag_workspace <workspace> <checkout or ""> <agents json>
retag_workspace() {
    local ws=$1 dir=$2 agents=$3 panes git_dir common b pane kind name label
    local ticket_id="" ticket_url="" ticket_title=""
    local -a token_args=() pane_args=()
    # Fields split on US (\037), not tab: tab is IFS whitespace, so an empty agent field would
    # collapse and a shell pane's cwd would be read as its agent kind.
    panes=$("$herdr_bin" pane list --workspace "$ws" 2>/dev/null \
        | jq -r '.result.panes[]? | [.pane_id, (.agent // ""), (.foreground_cwd // .cwd // "")] | join("\u001f")' 2>/dev/null) || panes=""
    [[ -n "$dir" ]] || dir=$(cut -d $'\037' -f3 <<<"$panes" | grep -m1 . || true)
    [[ -n "$dir" && -d "$dir" ]] || return 0
    git_dir=$(git -C "$dir" rev-parse --path-format=absolute --git-dir 2>/dev/null) || return 0
    common=$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0
    [[ "$git_dir" != "$common" ]] || return 0
    b=$(git -C "$dir" symbolic-ref --short -q HEAD) || return 0

    branch_ticket "$dir" "$b"
    [[ -z "$ticket_id" ]] || ticket_token_args "$ticket_id" "$ticket_url" "$ticket_title"
    "$herdr_bin" workspace report-metadata "$ws" --source "$metadata_source" \
        --token "repo=$(basename "$(dirname "$common")")" ${token_args[@]+"${token_args[@]}"} >/dev/null 2>&1 || true
    while IFS=$'\037' read -r pane kind _; do
        [[ -n "$pane" ]] || continue
        pane_args=(${token_args[@]+"${token_args[@]}"})
        if [[ -n "$kind" ]]; then
            name=$(jq -r --arg p "$pane" '[.[] | select(.pane_id == $p) | .name // empty][0] // empty' <<<"$agents")
            label=$(agent_label "$kind")
            [[ "$name" == rv-* ]] && label="$label review"
            pane_args+=(--display-agent "$label")
        fi
        [[ ${#pane_args[@]} -gt 0 ]] || continue
        "$herdr_bin" pane report-metadata "$pane" --source "$metadata_source" "${pane_args[@]}" >/dev/null 2>&1 || true
    done <<<"$panes"
}

# open-ticket <url>: the task plugin's Ctrl-click handler for Linear links. Focus the open
# workspace of that ticket's task, else open the link in the browser (Herdr opens nothing
# itself once a handler matches).
cmd_open_ticket() {
    local url=${1:?Linear link} ticket_id ticket_url ticket_slug branch ws=""
    parse_ticket "$url"
    if [[ -n "$ticket_id" ]] && server_running 2>/dev/null; then
        ws=$(ticket_workspace "$ticket_id")
    fi
    if [[ -n "$ws" ]] && "$herdr_bin" workspace focus "$ws" >/dev/null 2>&1; then
        return 0
    fi
    open_url "$url"
}

# ticket_workspace <ID>: the open workspace tagged with the ticket, else the one whose worktree
# branch carries its id (abc-12, abc-12-fix, me/abc-12-fix).
ticket_workspace() {
    local id=$1 list ws dir b slug
    list=$("$herdr_bin" workspace list 2>/dev/null) || return 0
    ws=$(jq -r --arg id "$id" '[.result.workspaces[]? | select(.tokens.linear_id? == $id)][0].workspace_id // empty' <<<"$list" 2>/dev/null)
    if [[ -n "$ws" ]]; then
        printf '%s\n' "$ws"
        return
    fi
    slug=$(slugify "$id")
    while IFS=$'\t' read -r ws dir; do
        [[ -n "$dir" ]] || continue
        b=$(git -C "$dir" symbolic-ref --short -q HEAD 2>/dev/null) || continue
        b=${b##*/}
        if [[ "$b" == "$slug" || "$b" == "$slug"-* ]]; then
            printf '%s\n' "$ws"
            return
        fi
    done < <(jq -r '.result.workspaces[]? | [.workspace_id, (.worktree.checkout_path // "")] | @tsv' <<<"$list" 2>/dev/null)
}
