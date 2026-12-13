# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across task/lib files
# herdr-task: Starting a task: start, tag and the interactive picker, in the TUI and the app.
# Sourced by task/bin/herdr-task, in the order it lists; not run on its own.

# In the Herdr desktop app (herdr-core), not a TUI pane: there is no herdr server to make a
# workspace in, and nothing to attach.
in_app() {
    [[ -n "${HC_TERMINAL_ID:-}" && -z "${HERDR_ENV:-}" ]]
}

# app_start <ref> <project> <title> <url> <agent> <prompt>: start for the desktop app, the same as
# its prefix+t (herdr-app/mods/task-start): prepare the worktree, then go to the space already
# open there or open one with the agent on the task. The space is not focused: an agent
# starting a sibling task carries on in its own.
app_start() {
    local ref=$1 project=$2 title=$3 url=$4 agent=$5 prompt=$6 p path label space terms
    local -a args=(--project "$project" --agent "$agent")
    [[ -n "$title" ]] && args+=(--title "$title")
    [[ -n "$url" ]] && args+=(--url "$url")
    p=$(cmd_prepare "$ref" "${args[@]}") || exit 1
    path=$(jq -r .path <<<"$p")
    label=$(jq -r .label <<<"$p")
    [[ -n "$prompt" ]] || prompt=$(jq -r .prompt <<<"$p")
    # A space made there, else one with a terminal inside it (as the mod's placeOf does).
    terms=$(hc ls --all 2>/dev/null | jq -c '[.terminals[]? | {key: .address, value: .cwd}] | from_entries' 2>/dev/null || true)
    [[ -n "$terms" ]] || terms='{}'
    space=$("$herdr_app_bin" ls 2>/dev/null | jq -r --arg d "$path" --argjson cwd "$terms" '
        [.spaces[]? | select(.machine == null)] as $local
        | ([$local[] | select(.folder == $d) | .id]
           + [$local[] | select(any(.tabs[]?.terminals[]?; ($cwd[.terminal] // "") as $c | $c == $d or ($c | startswith($d + "/")))) | .id])[0] // empty' 2>/dev/null || true)
    if [[ -n "$space" ]]; then
        note "a space is already open at $path ($space), no new agent"
    elif [[ "$agent" == none ]]; then
        "$herdr_app_bin" "do" space.new --name "$label" --folder "$path" --focus false >/dev/null
        note "opened space '$label' at $path"
    else
        "$herdr_app_bin" "do" space.new --name "$label" --folder "$path" --tab "$agent" \
            --argv "$(jq -nc --arg a "$agent" '[$a]')" --task "$prompt" --focus false >/dev/null
        note "opened space '$label' at $path with $agent on the task"
    fi
}

cmd_start() {
    local ref="" project="" title="" url_opt="" agent="$default_agent" prompt="" agent_async=false
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -p|--project) project=$2; shift 2 ;;
            -t|--title) title=$2; shift 2 ;;
            -u|--url) url_opt=$2; shift 2 ;;
            -a|--agent) agent=$2; shift 2 ;;
            --prompt) prompt=$2; shift 2 ;;
            --async-agent) agent_async=true; shift ;;
            -[a-z]|--[a-z]*) die "unknown option: $1" ;;  # option-shaped only: "- fix x" is a task
            *) [[ -z "$ref" ]] || die "unexpected argument: $1"; ref=$1; shift ;;
        esac
    done
    [[ -n "$ref" ]] || die "usage: herdr-task start <ticket link | id | branch> [options]"
    if in_app; then
        app_start "$ref" "${project:-$PWD}" "$title" "$url_opt" "$agent" "$prompt"
        return
    fi
    project=${project:-$(current_repo)}
    project=$(cd "$project" && pwd -P)
    git -C "$project" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "$project is not a git repository"
    server_running || die "herdr server is not running; start herdr first"

    local ticket_id ticket_url ticket_slug branch label ref_kind pr_slug pr_number pr_url pr_title="" pr_fork=""
    parse_ticket "$ref"
    if [[ "$ref_kind" == pr ]]; then
        pr_check_repo "$project"
        pr_resolve
        pr_fetch "$project"
        title=${title:-"#$pr_number $pr_title"}
    fi
    [[ -n "$url_opt" ]] && ticket_url=$url_opt
    # The sidebar's $linear token carries the ticket id, so the label is the title alone.
    if [[ -n "$ticket_id" ]]; then
        label="${title:-${ticket_slug//-/ }}"
        [[ -n "$label" ]] || label=$ticket_id   # bare id, no title: better the id than nothing
    else
        label="${title:-$branch}"
    fi
    label=$(cut_text 36 "$label")

    local worktrees existing_path response workspace_id checkout_path root_pane start already_open base=""
    local -a base_args=()
    worktrees=$("$herdr_bin" worktree list --cwd "$project")
    existing_path=$(jq -r --arg b "$branch" '.result.worktrees[] | select(.branch == $b) | .path' <<<"$worktrees" | head -n1)
    if [[ -z "$existing_path" && -n "$ticket_id" && -z "$ticket_slug" ]]; then
        # A bare id reopens the ticket's existing worktree even if that branch carries the slug.
        existing_path=$(jq -r --arg p "$branch-" '.result.worktrees[] | select(.branch != null) | select(.branch | startswith($p)) | .path' <<<"$worktrees" | head -n1)
    fi
    start=$SECONDS
    if [[ -n "$existing_path" ]]; then
        note "branch $branch already has a worktree at $existing_path, opening it"
        response=$("$herdr_bin" worktree open --cwd "$project" --path "$existing_path" --label "$label" --focus)
    else
        # Herdr starts a new branch from the checkout's HEAD, which may be stale or another
        # task's branch: start it where prepare does (origin's copy of it, else origin's default).
        if ! git -C "$project" show-ref -q --verify "refs/heads/$branch"; then
            base=$(new_branch_base "$project" "$branch")
            base_args=(--base "$base")
        fi
        response=$("$herdr_bin" worktree create --cwd "$project" --branch "$branch" \
            ${base_args[@]+"${base_args[@]}"} --label "$label" --focus)
    fi
    workspace_id=$(jq -r '.result.workspace.workspace_id' <<<"$response")
    checkout_path=$(jq -r '.result.worktree.path' <<<"$response")
    root_pane=$(jq -r '.result.root_pane.pane_id' <<<"$response")
    already_open=$(jq -r '.result.already_open // false' <<<"$response")
    note "workspace $workspace_id at $checkout_path ($((SECONDS - start))s)"
    # A branch made from origin's default must not track it (a push would go to main); one made
    # from origin's copy of itself tracks that.
    [[ -n "$base" && "$base" != "origin/$branch" ]] && git -C "$checkout_path" branch -q --unset-upstream 2>/dev/null || true
    [[ -n "$ticket_id" ]] && remember_team_repo "${ticket_id%%-*}" "$project"

    "$herdr_bin" workspace report-metadata "$workspace_id" --source "$metadata_source" \
        --token "repo=$(basename "$project")" >/dev/null
    if [[ -n "$ticket_id" ]]; then
        local -a token_args
        ticket_token_args "$ticket_id" "$ticket_url" "$title"
        "$herdr_bin" workspace report-metadata "$workspace_id" --source "$metadata_source" "${token_args[@]}" >/dev/null
        # A reopened worktree may sit on a longer branch than $branch (bare id): save on its own.
        save_ticket "$project" "$(git -C "$checkout_path" symbolic-ref --short -q HEAD || printf '%s' "$branch")" \
            "$ticket_id" "$ticket_url" "$title"
        remember_linear_org "$ticket_url"
    fi
    [[ -z "$existing_path" ]] && copy_env_files "$project" "$checkout_path"

    if [[ "$already_open" == true && "$agent" != none ]]; then
        # Its agent, if any, is already there; a prompt typed now would land in it.
        note "the workspace was already open; focused it, no new agent"
        agent=none
    fi
    if [[ "$agent" != none ]]; then
        local agent_name
        # Unique per workspace: a ticket retried after a closed workspace must not collide
        # with an agent name Herdr still holds.
        agent_name="$(slugify "${ticket_id:-$branch}")"
        # Workspace ids carry uppercase letters (w1V); agent names must be lowercase.
        agent_name="$(slugify "${agent_name:0:26}-${workspace_id#w}")"
        # Herdr agent names start with a letter (^[a-z][a-z0-9_-]{0,31}$): "2fa login bug".
        [[ "$agent_name" =~ ^[a-z] ]] || agent_name="t${agent_name:0:31}"
        if [[ -z "$prompt" ]]; then
            if [[ -n "$pr_url" ]]; then
                prompt="Review $pr_url with the pr-review skill."
            elif [[ -n "$ticket_id" ]]; then
                prompt="Work on ${ticket_url:-$ticket_id}. Groom it first (groom skill)."
                prompt="$prompt If the ticket has a parent issue, file this task under it: herdr-task stream set \"<parent issue title>\" --source ticket."
                [[ -z "$title" ]] && prompt="$prompt After reading it, name this Herdr workspace after its title, without the ticket id (the sidebar shows that already): herdr workspace rename \"\$HERDR_WORKSPACE_ID\" \"<ticket title>\"."
            else
                prompt="Task: ${title:-$branch}. Groom it first (groom skill)."
            fi
        fi
        if [[ "$agent_async" == true ]]; then
            # Let the popup close now; the agent keeps starting in the pane.
            detach "$0" agent-start "$agent_name" "$agent" "$root_pane" "$prompt"
            note "starting $agent as '$agent_name' in the background"
        else
            start_agent "$agent_name" "$agent" "$root_pane" "$prompt"
        fi
    fi

    # From a plain shell, attach after creating the workspace.
    if [[ -z "${HERDR_SOCKET_PATH:-}" ]]; then
        exec "$herdr_bin"
    fi
}

# Repository behind the focused Herdr workspace: its checkout, else its first pane's cwd.
focused_repo() {
    local ws cwd
    ws=$("$herdr_bin" workspace list 2>/dev/null | jq -r '.result.workspaces[] | select(.focused) | .worktree.repo_root // .workspace_id' | head -n1)
    [[ -n "$ws" ]] || return 0
    if [[ "$ws" == /* ]]; then
        printf '%s\n' "$ws"
        return
    fi
    cwd=$("$herdr_bin" pane list --workspace "$ws" 2>/dev/null | jq -r '.result.panes[0].cwd // empty')
    [[ -n "$cwd" ]] && git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || true
}

# The ticket to suggest: a Linear link or id sitting in the clipboard, so copy-link then
# prefix+t then Enter works.
clipboard_ticket() {
    command -v pbpaste >/dev/null 2>&1 || return 0
    local clip
    clip=$(pbpaste 2>/dev/null | head -n1 | tr -d '[:space:]')
    if [[ "$clip" =~ ^https?://[^/]*linear\.app/[^/]+/issue/ || "$clip" =~ ^[A-Za-z][A-Za-z0-9]*-[0-9]+$ ]]; then
        printf '%s' "$clip"
    fi
}

# Tag the current workspace with a ticket created after the work started (groom skill):
# sidebar tokens on the workspace and this pane, the label, and the branch renamed to carry
# the ticket id while nothing has been pushed yet.
cmd_tag() {
    local ref=${1:?ticket link or id} title="" ws=${HERDR_WORKSPACE_ID:-} ticket_id ticket_url ticket_slug branch
    shift
    while [[ $# -gt 0 ]]; do
        case $1 in
            -t|--title) title=$2; shift 2 ;;
            *) die "unknown option: $1" ;;
        esac
    done
    [[ -n "$ws" ]] || die "not inside a Herdr workspace (HERDR_WORKSPACE_ID unset)"
    parse_ticket "$ref"
    [[ -n "$ticket_id" ]] || die "'$ref' is not a Linear ticket link or id"
    [[ -n "$ticket_url" ]] || ticket_url=$(ticket_link "$ticket_id")
    local -a token_args
    ticket_token_args "$ticket_id" "$ticket_url" "$title"
    "$herdr_bin" workspace report-metadata "$ws" --source "$metadata_source" "${token_args[@]}" >/dev/null
    [[ -n "${HERDR_PANE_ID:-}" ]] && "$herdr_bin" pane report-metadata "$HERDR_PANE_ID" --source "$metadata_source" "${token_args[@]}" >/dev/null
    local label="${title:-${ticket_slug//-/ }}"
    [[ -n "$label" ]] || label=$ticket_id
    "$herdr_bin" workspace rename "$ws" "$(cut_text 36 "$label")" >/dev/null
    local current
    current=$(git branch --show-current 2>/dev/null || true)
    if [[ -n "$current" && "$current" != "$branch" ]] && ! git rev-parse --verify -q "$current@{upstream}" >/dev/null 2>&1; then
        git branch -m "$current" "$branch" && note "branch renamed $current -> $branch" && current=$branch
    fi
    # Saved on the branch (after any rename) so retag restores it after a Herdr restart.
    save_ticket . "$current" "$ticket_id" "$ticket_url" "$title"
    remember_linear_org "$ticket_url"
    local common
    if common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
        remember_team_repo "${ticket_id%%-*}" "$(dirname "$common")"
    fi
    note "workspace tagged with $ticket_id"
}

cmd_interactive() {
    local project ref suggestion ticket_id ticket_url ticket_slug branch ref_kind pr_slug pr_number pr_url
    suggestion=$(clipboard_ticket)
    # readline (-e) does its own line editing, so backspace works in the popup pty whatever
    # its erase setting; vi keys like everywhere else (Esc for normal mode). No -i: macOS
    # bash 3.2 lacks it, so the suggestion is the default.
    set -o vi
    if [[ -n "$suggestion" ]]; then
        read -e -r -p "Ticket link, id, branch, or task [$suggestion]: " ref || exit 0
    else
        read -e -r -p 'Ticket link, id, branch, or task: ' ref || exit 0
    fi
    ref=${ref:-$suggestion}
    [[ -n "$ref" ]] || exit 0
    parse_ticket "$ref"
    # Best guess first: the repo this ticket's team was last started in, then the focused one.
    # A PR link: the checkout of its repository first.
    if [[ "$ref_kind" == pr ]]; then
        project=$(pick_project "$(repo_for_slug "$pr_slug")" "$(focused_repo)") || exit 0
    else
        project=$(pick_project "$(team_repo "${ticket_id%%-*}")" "$(focused_repo)") || exit 0
    fi
    # Free text is the title and first prompt; a ticket or a branch name passes through.
    if [[ "$ref_kind" == task ]]; then
        cmd_start "$ref" --project "$project" --title "$ref" --async-agent
    else
        cmd_start "$ref" --project "$project" --async-agent
    fi
}
