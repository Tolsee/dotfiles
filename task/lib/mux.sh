# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across task/lib files
# herdr-task: The terminal that review, ship and prune drive: the Herdr TUI (herdr) or Rex (rex).
# One set of operations here, so each flow is written once. task/bin/rex-task runs herdr-task
# with TASK_MUX=rex and REX_SESSION set; everything else drives the TUI. A pane is a Herdr pane
# or a Rex block; a workspace is a Herdr workspace or a Rex session.
# Sourced by task/bin/herdr-task, in the order it lists; not run on its own.

mux=${TASK_MUX:-herdr}
case "$mux" in herdr | rex) ;; *) die "TASK_MUX is herdr or rex, not $mux" ;; esac

# mux_ready: the terminal can be driven.
mux_ready() {
    case "$mux" in
        herdr) server_running || fail "herdr server is not running; start herdr first" ;;
        rex) rex_find || fail "rex not found" ;;
    esac
}

# mux_target [PANE]: the given pane, else the calling one, else the focused one.
mux_target() {
    case "$mux" in
        herdr) target_pane "${1:-}" ;;
        rex)
            local block=${1:-${REX_BLOCK:-}}
            [[ -n "${REX_SESSION:-}" ]] || return 1
            [[ -n "$block" ]] || block=$("$rex_bin" session inspect "$REX_SESSION" --json 2>/dev/null \
                | jq -r '.active_window_id as $w | first(.windows[] | select(.window_id == $w) | .focused_block_id) // empty')
            [[ -n "$block" ]] || return 1
            printf '%s\n' "$block" ;;
    esac
}

# --- Herdr TUI ---

# target_pane [PANE]: the given pane, else the calling pane (an agent's own pane, or the
# focused pane a plugin action runs for), else the focused pane.
target_pane() {
    local pane=${1:-${HERDR_PANE_ID:-}} ws
    if [[ -z "$pane" ]]; then
        ws=$("$herdr_bin" workspace list | jq -r '.result.workspaces[] | select(.focused) | .workspace_id' | head -n1)
        [[ -n "$ws" ]] || return 1
        pane=$("$herdr_bin" pane list --workspace "$ws" | jq -r '[.result.panes[] | select(.focused)][0].pane_id // empty')
    fi
    [[ -n "$pane" ]] || return 1
    printf '%s\n' "$pane"
}

split_pane() {
    "$herdr_bin" pane split "$1" --direction "$2" --cwd "$3" --no-focus | jq -re '.result.pane.pane_id'
}

# Linear link the workspace was tagged with by start or tag.
workspace_ticket_url() {
    "$herdr_bin" workspace get "$1" 2>/dev/null \
        | jq -r '.result.workspace.tokens.linear_url // empty' 2>/dev/null || true
}

# --- Rex ---

rex_process() { "$rex_bin" block call -s "$REX_SESSION" -b "$1" process 2>/dev/null; }

# rex_session_dir <session>: the working directory of the session's first terminal.
rex_session_dir() {
    local block
    block=$("$rex_bin" block ls -s "$1" --json 2>/dev/null \
        | jq -r 'first(.blocks[] | select(.creator_name == "com.superlogical.terminal") | .block_id) // empty')
    [[ -n "$block" ]] || return 0
    "$rex_bin" block call -s "$1" -b "$block" process 2>/dev/null | jq -r '.foreground.cwd // .child.cwd // empty'
}

# rex_sessions_in <dir>: the sessions whose first terminal sits in dir or below it.
rex_sessions_in() {
    local dir id cwd
    dir=$(cd "$1" 2>/dev/null && pwd -P || printf '%s' "$1")
    while read -r id; do
        [[ -n "$id" ]] || continue
        cwd=$(rex_session_dir "$id")
        cwd=$(cd "$cwd" 2>/dev/null && pwd -P || printf '%s' "$cwd")
        [[ -n "$cwd" && ( "$cwd" == "$dir" || "$cwd" == "$dir"/* ) ]] && printf '%s\n' "$id"
    done < <("$rex_bin" ls --json 2>/dev/null | jq -r '.sessions[].session_id')
    return 0
}

# --- One interface ---

# mux_load_pane <pane>: sets pane_ws (its workspace or session) and pane_cwd.
mux_load_pane() {
    case "$mux" in
        herdr)
            local info
            info=$("$herdr_bin" pane get "$1" 2>/dev/null) || fail "pane $1 not found"
            pane_ws=$(jq -r '.result.pane.workspace_id // empty' <<<"$info")
            pane_ws=${pane_ws:-${1%%:*}}
            pane_cwd=$(jq -r '.result.pane.foreground_cwd // .result.pane.cwd // empty' <<<"$info") ;;
        rex)
            pane_ws=$REX_SESSION
            pane_cwd=$(rex_process "$1" | jq -r '.foreground.cwd // .child.cwd // empty') ;;
    esac
    [[ -n "$pane_cwd" ]] || fail "no working directory for pane $1"
}

# mux_alive <pane>: the pane still exists.
mux_alive() {
    case "$mux" in
        herdr) "$herdr_bin" pane get "$1" >/dev/null 2>&1 ;;
        rex) "$rex_bin" block ls -s "$REX_SESSION" --json 2>/dev/null | jq -e --arg b "$1" 'any(.blocks[]; .block_id == $b)' >/dev/null ;;
    esac
}

# mux_panes <workspace>: its panes, in layout order.
mux_panes() {
    case "$mux" in
        herdr) "$herdr_bin" pane list --workspace "$1" 2>/dev/null | jq -r '.result.panes[].pane_id' ;;
        rex) "$rex_bin" block ls -s "$1" --json 2>/dev/null | jq -r '.blocks[] | select(.creator_name == "com.superlogical.terminal") | .block_id' ;;
    esac
}

# mux_is_agent <pane>: Claude, Codex or another agent runs in it.
mux_is_agent() {
    case "$mux" in
        herdr) "$herdr_bin" agent get "$1" >/dev/null 2>&1 ;;
        rex) rex_process "$1" | jq -e '
                (.foreground // .child // {}) as $p
                | [$p.name, $p.argv0, $p.invoked_path, $p.path] | map((. // "") | split("/") | last)
                | any(. == "claude" or . == "codex")' >/dev/null 2>&1 ;;
    esac
}

# mux_split <pane> <right|down> <cwd> <label> [cmd...]: a new pane beside pane, unfocused,
# named label; prints its id. Rex runs cmd in place of the shell, Herdr opens a shell.
mux_split() {
    local from=$1 dir=$2 cwd=$3 label=$4 new
    shift 4
    case "$mux" in
        herdr)
            new=$(split_pane "$from" "$dir" "$cwd") || return 1
            "$herdr_bin" pane rename "$new" "$label" >/dev/null 2>&1 || true ;;
        rex)
            [[ "$dir" == down ]] && dir=below
            new=$("$rex_bin" split -s "$REX_SESSION" -b "$from" --split="$dir" --focus=false -c "$cwd" --label "$label" --json ${1+-- "$@"} \
                | jq -r '.block_ids[0] // empty') ;;
    esac
    [[ -n "$new" ]] || return 1
    printf '%s\n' "$new"
}

# mux_agent_beside <pane> <right|down> <cwd> <name> <kind> <prompt> <label>: start agent kind
# in a new pane beside pane with prompt as its first prompt; prints the pane.
mux_agent_beside() {
    local new
    case "$mux" in
        herdr)
            new=$(mux_split "$1" "$2" "$3" "$5 $7") || return 1
            start_agent "$4" "$5" "$new" "$6" "$7" ;;
        rex) new=$(mux_split "$1" "$2" "$3" "$5 $7" "$5" "$6") || return 1 ;;
    esac
    printf '%s\n' "$new"
}

# mux_run_beside <pane> <right|down> <cwd> <label> <command> <done>: run a shell command in a
# new pane beside pane, with a notification titled done when it ends; prints the pane.
mux_run_beside() {
    local new
    case "$mux" in
        herdr)
            new=$(mux_split "$1" "$2" "$3" "$4") || return 1
            "$herdr_bin" pane run "$new" "$5; herdr notification show $(printf %q "$6") --sound done" >/dev/null \
                || note "could not start '$5' in pane $new" ;;
        rex) new=$(mux_split "$1" "$2" "$3" "$4" zsh -lc "$5; exec zsh") || return 1 ;;
    esac
    printf '%s\n' "$new"
}

# mux_prompt <pane> <text>: type text into the agent in pane and submit it. Fails with the
# reason on stdout: "blocked" when the agent waits for an answer.
mux_prompt() {
    local err
    case "$mux" in
        herdr)
            err=$("$herdr_bin" agent prompt "$1" "$2" 2>&1 >/dev/null) && return 0
            if [[ "$err" == *agent_blocked* ]]; then echo blocked; else printf '%s\n' "$err"; fi
            return 1 ;;
        rex) "$rex_bin" send --submit -s "$REX_SESSION" -b "$1" "$2" >/dev/null 2>&1 || { echo "rex send failed"; return 1; } ;;
    esac
}

# mux_ticket <workspace> <repo> <branch>: sets t_id and t_url, the task's Linear ticket: the
# workspace's sidebar tag in Herdr, else what start saved on the branch.
mux_ticket() {
    t_id="" t_url=""
    if [[ "$mux" == herdr ]]; then
        local tokens
        tokens=$("$herdr_bin" workspace get "$1" 2>/dev/null | jq -c '.result.workspace.tokens // {}' 2>/dev/null || echo '{}')
        t_id=$(jq -r '.linear_id // empty' <<<"$tokens")
        t_url=$(jq -r '.linear_url // empty' <<<"$tokens")
    fi
    if [[ -z "$t_url" ]]; then
        local ticket_id="" ticket_url="" ticket_title="" ticket_guessed=false
        branch_ticket "$2" "$3"
        [[ "$ticket_guessed" == true ]] || { t_id=$ticket_id t_url=$ticket_url; }
    fi
    return 0
}

# mux_pr_opened <pane> <url>: remember the PR ship opened (Herdr's prefix+o reads it).
mux_pr_opened() {
    [[ "$mux" == herdr ]] || return 0
    # The sidebar's PR badge is herdr-github's ($prs), and pane tokens are one map shared by
    # every source, so `pr` (herdr-github's) is neither set nor cleared here.
    "$herdr_bin" pane report-metadata "$1" --source "$metadata_source" --token "pr_url_1=$2" >/dev/null 2>&1 || true
}

# mux_worktrees <dir>: the worktrees of dir's repository, as `herdr worktree list` prints them:
# {result: {source: {repo_root}, worktrees: [{path, branch, open_workspace_id, is_prunable,
# is_linked_worktree}]}}. In Rex the open workspace is a session working in the worktree.
mux_worktrees() {
    case "$mux" in
        herdr) "$herdr_bin" worktree list --cwd "$1" ;;
        rex)
            local root wt="" b="" prunable=false first=true line rows=""
            root=$(git -C "$1" worktree list --porcelain | sed -n '1s/^worktree //p')
            [[ -n "$root" ]] || fail "$1 is not a git repository"
            while IFS= read -r line; do
                case "$line" in
                    "worktree "*) wt=${line#worktree } b="" prunable=false ;;
                    "branch "*) b=${line#branch refs/heads/} ;;
                    prunable*) prunable=true ;;
                    "")
                        if [[ -n "$wt" ]]; then
                            rows+=$(jq -nc --arg p "$wt" --arg b "$b" --argjson pr "$prunable" --argjson linked "$([[ $first == true ]] && echo false || echo true)" \
                                --arg ws "$([[ $first == true || $prunable == true ]] || rex_sessions_in "$wt" | head -n1)" \
                                '{path: $p, branch: (if $b == "" then null else $b end), open_workspace_id: (if $ws == "" then null else $ws end),
                                  is_prunable: $pr, is_linked_worktree: $linked}')$'\n'
                            first=false
                        fi
                        wt="" ;;
                esac
            done < <(git -C "$root" worktree list --porcelain; echo)
            jq -sc --arg r "$root" '{result: {source: {repo_root: $r}, worktrees: .}}' <<<"$rows" ;;
    esac
}

# mux_close_worktree <workspace> <path>: close what works in the worktree before it goes. Herdr
# removes the workspace and its checkout together; Rex closes every session there, the calling
# one last (mux_finish), and leaves the checkout to git.
mux_close_worktree() {
    case "$mux" in
        herdr) "$herdr_bin" worktree remove --workspace "$1" >/dev/null ;;
        rex)
            local id
            while read -r id; do
                [[ -n "$id" ]] || continue
                if [[ "$id" == "${REX_SESSION:-}" ]]; then mux_close_last=$id
                else "$rex_bin" kill "$id" >/dev/null 2>&1 || true; fi
            done < <(rex_sessions_in "$2") ;;
    esac
}
mux_close_last=""

# mux_finish: what had to wait for the end (closing the calling Rex session).
mux_finish() {
    [[ -z "$mux_close_last" ]] || "$rex_bin" kill "$mux_close_last" >/dev/null 2>&1 || true
}
