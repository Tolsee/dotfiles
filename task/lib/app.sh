# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across task/lib files
# herdr-task: The Herdr app's task mods: projects, parse, clone and prepare.
# Sourced by task/bin/herdr-task, in the order it lists; not run on its own.

# --- The Herdr app's task mods (herdr-app/mods/task-start, task-projects) -------------------
# JSON on stdout, notes on stderr; no herdr server. The mod opens the space itself.

# The main checkout behind a folder (a worktree's repository), else nothing.
repo_of() {
    local common
    common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0
    if [[ "$common" == */.git ]]; then
        printf '%s\n' "${common%/.git}"
    else
        git -C "$1" rev-parse --show-toplevel 2>/dev/null || true
    fi
}

# json_projects [preferred...]: the preferred repositories, then every one under the roots.
json_projects() {
    local -a roots=()
    {
        printf '%s\n' "$@"
        if [[ -n "$project_roots" ]]; then
            IFS=: read -r -a roots <<<"$project_roots"
            find "${roots[@]}" -mindepth 2 -maxdepth 2 -name .git 2>/dev/null | sed 's#/\.git$##' | sort
        fi
    } | grep -v '^$' | awk '!seen[$0]++' | jq -R . | jq -sc .
}

# projects [--cwd DIR]: {"projects": [...]}, the focused repository first.
cmd_projects() {
    local cwd="" here=""
    [[ "${1:-}" == --cwd ]] && cwd=${2:-}
    [[ -n "$cwd" ]] && here=$(repo_of "$cwd")
    jq -nc --argjson p "$(json_projects "$here")" '{projects: $p}'
}

# jev_rank <ref>: reads repository paths on stdin and prints "path<TAB>probability" for the
# ones TypeSafe's Jev thinks the task belongs in (5% or more, likeliest first). Silent without
# TYPESAFE_API_KEY, with HERDR_TASK_JEV=0, or when Jev doesn't answer within 3 seconds.
# The same question rex-task asks.
jev_rank() {
    [[ -n "${TYPESAFE_API_KEY:-}" && "${HERDR_TASK_JEV:-1}" != 0 ]] || return 0
    command -v curl >/dev/null 2>&1 || return 0
    local body
    body=$(jq -R -s --arg task "${1:0:500}" '
        split("\n") | map(select(. != "")) as $paths
        | { model: "jev-latest",
            state: { task: $task },
            questions: { project: {
                type: "choice",
                instructions: "The task is a Linear ticket link, a branch name or a short description. Which repository is it most likely to be done in?",
                criteria: ($paths | map({ key: ., value: "Repository \(split("/")[-1]) in \(split("/")[-2])" }) | from_entries) } } }')
    curl -fsS -m 3 "${TYPESAFE_BASE_URL:-https://api.typesafe.ai}/v1/systemone" \
        -H 'content-type: application/json' -H "authorization: Bearer $TYPESAFE_API_KEY" -d "$body" 2>/dev/null \
        | jq -r '.answers.project.probabilities // {} | to_entries | map(select(.value >= 0.05))
                 | sort_by(-.value)[] | "\(.key)\t\(.value)"' 2>/dev/null || true
}

# parse <ref> [--cwd DIR] [--jev]: what prefix+t would start, for the popup's preview: kind
# (ticket, branch or task), ticket id and link, branch, title (free text), and the projects with
# the best guess first (this ticket's team's last repository, then the focused one). --jev asks
# Jev too (up to 3 s): its picks go first and chances maps each to its probability.
cmd_parse() {
    local ref="" cwd="" jev="" kind title="" team="" here="" projects chances="{}" ranked
    local ticket_id ticket_url ticket_slug branch ref_kind pr_slug pr_number pr_url pr_title="" pr_fork="" clone=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --cwd) cwd=${2:-}; shift 2 ;;
            --jev) jev=1; shift ;;
            -[a-z]|--[a-z]*) die "unknown option: $1" ;;  # option-shaped only: "- fix x" is a task
            *) [[ -z "$ref" ]] || die "unexpected argument: $1"; ref=$1; shift ;;
        esac
    done
    [[ -n "$ref" ]] || die "usage: herdr-task parse <ticket | branch | task> [--cwd DIR] [--jev]"
    parse_ticket "$ref"
    kind=$ref_kind
    [[ "$kind" == ticket ]] && team=$(team_repo "${ticket_id%%-*}")
    [[ "$kind" == task ]] && title=$ref
    if [[ "$kind" == pr ]]; then
        pr_resolve
        title=$pr_title team=$(repo_for_slug "$pr_slug")
        [[ -z "$team" ]] && clone=$pr_slug  # not cloned yet: the popup offers to clone it
    fi
    [[ -n "$cwd" ]] && here=$(repo_of "$cwd")
    projects=$(json_projects "$team" "$here")
    if [[ -n "$jev" && "$kind" != pr ]]; then
        ranked=$(jq -r '.[]' <<<"$projects" | jev_rank "$ref" || true)  # jev_rank may not read: SIGPIPE
        if [[ -n "$ranked" ]]; then
            chances=$(jq -R -s 'split("\n") | map(select(. != "") | split("\t") | {key: .[0], value: (.[1] | tonumber)}) | from_entries' <<<"$ranked")
            projects=$(jq -c --argjson c "$chances" '($c | to_entries | sort_by(-.value) | map(.key)) + . | reduce .[] as $p ([]; if index([$p]) then . else . + [$p] end)' <<<"$projects")
        fi
    fi
    jq -nc --arg kind "$kind" --arg id "$ticket_id" --arg url "$ticket_url" --arg branch "$branch" \
        --arg title "$title" --argjson projects "$projects" --argjson chances "$chances" \
        --arg pr "$pr_number" --arg pr_url "$pr_url" --arg clone "$clone" \
        '{kind: $kind, ticket_id: $id, ticket_url: $url, branch: $branch, title: $title, projects: $projects, chances: $chances,
          pr: $pr, pr_url: $pr_url, clone: $clone}'
}

# default_owner: the GitHub owner most checkouts under the roots come from (the org).
default_owner() {
    local -a roots=()
    local dir
    [[ -n "$project_roots" ]] || return 0
    IFS=: read -r -a roots <<<"$project_roots"
    # A missing root fails find; the other roots still count.
    { find "${roots[@]}" -mindepth 2 -maxdepth 2 -name .git 2>/dev/null || true; } | sed 's#/\.git$##' \
        | while read -r dir; do printf '%s\n' "$(origin_slug "$dir")"; done \
        | awk -F/ 'NF == 2 { n[$1]++ } END { for (o in n) print n[o], o }' | sort -k1,1nr -k2 | awk 'NR == 1 { print $2 }'
}

# clone <owner/name | name>: {path, repo}, the checkout of that GitHub repository under the
# project roots, cloned with gh into the first root when there is none (prefix+t's Clone row).
cmd_clone() {
    local repo=${1:-} first dest found err
    [[ -n "$repo" && $# -eq 1 ]] || die "usage: herdr-task clone <owner/name | name>"
    [[ -n "$project_roots" ]] || die "no project roots to clone into: set HERDR_TASK_PROJECT_ROOTS"
    repo=${repo#https://github.com/} repo=${repo#git@github.com:} repo=${repo%/} repo=${repo%.git}
    if [[ "$repo" != */* ]]; then
        first=$(default_owner)
        [[ -n "$first" ]] || die "which owner is $repo under? search owner/$repo"
        repo="$first/$repo"
    fi
    [[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "not a GitHub repository: $1"
    found=$(repo_for_slug "$repo")
    if [[ -z "$found" ]]; then
        command -v gh >/dev/null 2>&1 || die "gh is required to clone"
        first=${project_roots%%:*}
        dest="$first/${repo#*/}"
        [[ -e "$dest" ]] && die "$dest is in the way, and it is not a checkout of $repo"
        mkdir -p "$first"
        err=$(GH_NO_UPDATE_NOTIFIER=1 gh repo clone "$repo" "$dest" -- -q 2>&1 >/dev/null) \
            || die "cloning $repo failed: $(tail -n1 <<<"$err")"
        found=$dest
    fi
    jq -nc --arg path "$found" --arg repo "$repo" '{path: $path, repo: $repo}'
}

# prepare <ref> --project DIR [--kind K] [--title T] [--url URL] [--agent KIND]: the worktree for a ticket, branch or
# task (the branch's own worktree if it has one), the ticket saved on its branch as start
# does, env files copied. Prints {path, branch, label, existing, agent, prompt, ticket_id,
# ticket_url}; the mod opens or focuses the space and starts the agent.
# prepare --branch NAME ...: NAME is the branch as it is, never read as a ticket (a PR's head:
# pr-5 or fix-123 are not Linear tickets).
cmd_prepare() {
    local ref="" project="" title="" url_opt="" agent="$default_agent" ticket_id ticket_url ticket_slug branch literal="" ref_kind kind=""
    local pr_slug="" pr_number="" pr_url="" pr_title="" pr_fork=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -p|--project) project=$2; shift 2 ;;
            -k|--kind) kind=$2; shift 2 ;;
            -t|--title) title=$2; shift 2 ;;
            -u|--url) url_opt=$2; shift 2 ;;
            -a|--agent) agent=$2; shift 2 ;;
            -b|--branch) literal=$2; ref=$2; shift 2 ;;
            -[a-z]|--[a-z]*) die "unknown option: $1" ;;  # option-shaped only: "- fix x" is a task
            *) [[ -z "$ref" ]] || die "unexpected argument: $1"; ref=$1; shift ;;
        esac
    done
    [[ -n "$ref" && -n "$project" ]] || die "usage: herdr-task prepare <ticket | branch | task> --project DIR"
    case "$kind" in ""|groom|short|review) ;; *) die "unknown kind: $kind (groom, short or review)" ;; esac
    project=$(repo_of "$project")
    [[ -n "$project" ]] || die "not a git repository"
    if [[ -n "$literal" ]]; then
        git check-ref-format --branch "$literal" >/dev/null 2>&1 || die "not a branch name: $literal"
        ticket_id="" ticket_url="" ticket_slug="" branch=$literal ref_kind=branch
    else
        parse_ticket "$ref"
    fi
    [[ -n "$url_opt" && -n "$ticket_id" ]] && ticket_url=$url_opt
    # Free text is the title and the first prompt; its slug is the branch.
    [[ "$ref_kind" != task ]] || title=${title:-$ref}
    # A PR link: its head branch (a fork's fetched as pr-<n>), titled "#<n> <title>", reviewed.
    if [[ "$ref_kind" == pr ]]; then
        pr_check_repo "$project"
        pr_resolve
        pr_fetch "$project"
        title=${title:-"#$pr_number $pr_title"}
    fi
    [[ -n "$kind" ]] || { [[ "$ref_kind" == pr ]] && kind=review || kind=groom; }

    local path existing=false bare=""
    [[ -n "$ticket_id" && -z "$ticket_slug" ]] && bare=1
    # The branch's worktree, or for a bare id one on an id-slug branch.
    path=$(git -C "$project" worktree list --porcelain | awk -v b="refs/heads/$branch" -v p="refs/heads/$branch-" -v bare="$bare" '
        /^worktree / { wt = substr($0, 10) }
        /^branch / { r = substr($0, 8); if (r == b || (bare && index(r, p) == 1)) { print wt; exit } }')
    if [[ -n "$path" ]]; then
        existing=true
        note "branch $branch already has a worktree at $path, opening it"
    else
        path="$worktrees_dir/$(basename "$project")/${branch//\//-}"
        mkdir -p "$(dirname "$path")"
        # A fetch is a network round trip (3-4 s), so it is not on the way to the worktree. A branch
        # the person named may already be on origin: ask for just that one. New work (a ticket, a
        # task) starts from the cached origin default; a fetch in the background keeps the cache
        # fresh for the next start.
        if [[ "$ref_kind" == branch ]]; then
            git -C "$project" fetch -q origin "$branch" 2>/dev/null || true
        else
            (git -C "$project" fetch -q origin >/dev/null 2>&1 &)
        fi
        if git -C "$project" show-ref -q --verify "refs/heads/$branch"; then
            git -C "$project" worktree add -q "$path" "$branch" >&2 || die "git worktree add failed"
        elif git -C "$project" show-ref -q --verify "refs/remotes/origin/$branch"; then
            # Published but never checked out here: start from its commits, tracking it.
            git -C "$project" worktree add -q --track -b "$branch" "$path" "origin/$branch" >&2 || die "git worktree add failed"
        else
            local base
            base=$(new_branch_base "$project" "$branch" nofetch)
            git -C "$project" worktree add -q -b "$branch" "$path" "$base" >&2 || die "git worktree add failed"
            git -C "$path" branch -q --unset-upstream 2>/dev/null || true
        fi
        copy_env_files "$project" "$path" >&2
    fi

    local b label rest
    b=$(git -C "$path" symbolic-ref --short -q HEAD || printf '%s' "$branch")
    if [[ -n "$ticket_id" ]]; then
        save_ticket "$project" "$b" "$ticket_id" "$ticket_url" "$title"
        remember_team_repo "${ticket_id%%-*}" "$project"
        remember_linear_org "$ticket_url"
        # A saved link carries the slug; keep it over one rebuilt from a bare id.
        ticket_url=$(git -C "$project" config --get "branch.$b.linear-url" 2>/dev/null || true)
        if [[ -z "$title" ]]; then
            title=$(git -C "$project" config --get "branch.$b.linear-title" 2>/dev/null || true)
        fi
        if [[ -z "$ticket_url" ]]; then
            ticket_url=$(ticket_link "$ticket_id")
            save_ticket "$project" "$b" "$ticket_id" "$ticket_url" ""
        fi
        # The app has no sidebar ticket token, so the space name carries the id.
        rest=${b#"$(slugify "$ticket_id")"}
        rest=${rest#-}
        label="$ticket_id ${title:-${rest//-/ }}"
    else
        label=${title:-$b}
    fi
    label=${label% }
    label=$(cut_text 48 "$label")

    local prompt=""
    if [[ "$agent" != none ]]; then
        local what
        if [[ -n "$pr_url" ]]; then what=$pr_url
        elif [[ -n "$ticket_id" ]]; then what=${ticket_url:-$ticket_id}
        else what=${title:-$b}; fi
        case "$kind" in
            groom) prompt="Work on $what. Groom it first (groom skill)." ;;
            short) prompt="Work on $what. It is a small change: skip grooming, make it, then ship it." ;;
            review) prompt="Review $what with the pr-review skill." ;;
        esac
        if [[ -n "$ticket_id" && "$kind" != review ]]; then
            prompt+=' If the ticket has a parent issue, file this task under it: herdr-task stream set "<parent issue title>" --source ticket.'
        fi
        if [[ -n "$ticket_id" && -z "$title" ]]; then
            # shellcheck disable=SC2016
            prompt+=' After reading it, name this Herdr space after it: herdr-app do space.rename --id "$(herdr-app ls | jq -r --arg t "$HC_TERMINAL_ID" '\''.spaces[] | select(any(.tabs[].terminals[]; .terminal == $t)) | .id'\'')" --name "'"$ticket_id"' <ticket title>".'
        fi
    fi
    jq -nc --arg path "$path" --arg branch "$b" --arg label "$label" --argjson existing "$existing" \
        --arg agent "$agent" --arg prompt "$prompt" --arg id "$ticket_id" --arg url "$ticket_url" \
        '{path: $path, branch: $branch, label: $label, existing: $existing,
          agent: (if $agent == "none" then null else $agent end), prompt: $prompt, ticket_id: $id, ticket_url: $url}'
}
