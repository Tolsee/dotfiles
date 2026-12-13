# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across task/lib files
# herdr-task: Task links and the shared PR cache, plus the TUI pane helpers they use.
# Sourced by task/bin/herdr-task, in the order it lists; not run on its own.

# stop_codex_brokers <path>: shut down the Codex Claude Code plugin's app-server brokers for a
# workspace path, in its own data dir and in codex-review's. They outlive crashed or subagent
# sessions, so a closed workspace is the last chance to stop them.
stop_codex_brokers() {
    local hook data_dir
    hook=$(ls -d "$HOME"/.claude/plugins/cache/openai-codex/codex/*/scripts/session-lifecycle-hook.mjs 2>/dev/null | sort -V | tail -n 1) || true
    [[ -n "$hook" ]] && command -v node >/dev/null 2>&1 || return 0
    for data_dir in "$HOME/.claude/plugins/data/codex-openai-codex" "$HOME/.codex-review/companion"; do
        [[ -d "$data_dir" ]] || continue
        jq -cn --arg cwd "$1" '{cwd: $cwd, hook_event_name: "SessionEnd"}' |
            (cd "$1" && env -u CODEX_COMPANION_APP_SERVER_ENDPOINT CLAUDE_PLUGIN_DATA="$data_dir" \
                node "$hook" SessionEnd) >/dev/null 2>&1 || true
    done
}

# In a popup the window closes with the script, so hold the message until a key is pressed.
fail_open() {
    note "$*"
    if [[ -t 0 ]]; then
        printf 'press any key' >&2
        read -r -n1 -s
    fi
    exit 1
}

# Octicons (Nerd Font) for the link picker, as raw UTF-8 bytes like the glyphs above.
i_pr=$(printf '\357\220\207')        # nf-oct-git_pull_request
i_diff=$(printf '\357\223\222')      # nf-oct-file_diff
i_checks=$(printf '\357\221\236')    # nf-oct-checklist
i_fail=$(printf '\357\224\257')      # nf-oct-x_circle
i_compare=$(printf '\357\221\277')   # nf-oct-git_compare
i_branch=$(printf '\357\220\230')    # nf-oct-git_branch

# --- Task links, shared by every UI ------------------------------------------------------
# The TUI's prefix+o, the app's prefix+o popup and status bar (herdr-app/mods) and the Claude
# status line all read a task's links and PR through these, so they agree and share one PR
# cache: what git knows is instant, the PR comes from the cache, and gh refreshes it.

# One file per "<checkout>\t<branch>": gh pr view's JSON, empty when the branch has no PR.
pr_cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/herdr-task/prs"
pr_fields=number,url,title,state,isDraft,reviewDecision,statusCheckRollup,headRefOid
pr_cache_file() {
    local name="$1@$2"
    printf '%s/%s.json' "$pr_cache_dir" "${name//\//%}"
}

# pr_get <checkout> <branch> <max-age> [stale-ok]: the branch's PR JSON, nothing when it has
# none. Served from the cache when younger than max-age seconds (-1: any age, never asks gh;
# 0: always asks). gh runs in the checkout without a branch argument, so fork PR checkouts
# (pr-<n>) resolve too. A failed gh (offline, rate limit) keeps the cached answer. With
# stale-ok it never waits: the cached answer, whatever its age, and an older one is refreshed
# in the background (for callers with a deadline, like the Claude status line).
pr_get() {
    local top=$1 b=$2 max=$3 stale_ok=${4:-} file mtime out err
    file=$(pr_cache_file "$top" "$b")
    if [[ -f "$file" ]]; then
        mtime=$(stat -c %Y "$file" 2>/dev/null || stat -f %m "$file" 2>/dev/null || echo 0)
        if (( max < 0 || $(date +%s) - mtime < max )); then
            cat "$file"
            return 0
        fi
        [[ -z "$stale_ok" ]] || cat "$file"
    elif (( max < 0 )); then
        return 0
    fi
    command -v gh >/dev/null 2>&1 || return 0
    mkdir -p "$pr_cache_dir" 2>/dev/null || return 0
    if [[ -n "$stale_ok" ]]; then
        # One refresh at a time per branch; a lock left by a killed one expires in two minutes.
        if [[ -d "$file.lock" ]] && [[ -n "$(find "$file.lock" -maxdepth 0 -mmin +2 2>/dev/null)" ]]; then
            rmdir "$file.lock" 2>/dev/null || true
        fi
        mkdir "$file.lock" 2>/dev/null || return 0
        ( pr_get "$top" "$b" 0 >/dev/null 2>&1; rmdir "$file.lock" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
        return 0
    fi
    err="$file.$$.err"
    if out=$(cd "$top" && GH_NO_UPDATE_NOTIFIER=1 gh pr view --json "$pr_fields" 2>"$err"); then
        printf '%s\n' "$out" > "$file.$$" && mv -f "$file.$$" "$file"
        rm -f "$file.error"
        printf '%s\n' "$out"
    elif grep -qi 'no pull requests found' "$err" 2>/dev/null; then
        : > "$file.$$" && mv -f "$file.$$" "$file"
        rm -f "$file.error"
    else
        # For the status bar: the cached answer stays, its age shows, and the error says why it is old.
        head -n1 "$err" > "$file.error" 2>/dev/null
        [[ -f "$file" ]] && cat "$file"
    fi
    rm -f "$err"
}

# pr [--cwd DIR] [--max-age N] [--stale-ok]: the PR of DIR's branch as JSON (nothing when
# none), from the shared cache when younger than N seconds (default 60, the status line's
# pace). --stale-ok answers from the cache at once and refreshes an old answer in the
# background.
cmd_pr() {
    local cwd=$PWD max=60 stale="" top b
    while [[ $# -gt 0 ]]; do
        case $1 in
            --cwd) cwd=$2; shift 2 ;;
            --max-age) max=$2; shift 2 ;;
            --stale-ok) stale=1; shift ;;
            *) die "unknown option: $1" ;;
        esac
    done
    top=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || return 0
    b=$(git -C "$top" symbolic-ref --short -q HEAD) || return 0
    pr_get "$top" "$b" "$max" "$stale"
}

# The rows every UI shows, in this order: the ticket; the PR, its failing checks, the checks and
# its changed files (or a compare view before there is a PR); uncommitted changes; the branch.
# shellcheck disable=SC2016
links_jq='
def failed: ["FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE"];
def passed: ["SUCCESS", "NEUTRAL", "SKIPPED", "COMPLETED"];
def st: ([.conclusion, .state, .status] | map(select(. != null and . != "")) | (.[0] // "")) | ascii_upcase;
def nonempty: select(. != null and . != "");
# GitHub keeps every run of a check (a cancelled one, then its re-run): the latest run of each
# workflow/check name stands for it, as in gh pr checks and the PR page. A run not finished yet
# is the newest whatever its timestamps (a queued one has none).
def unfinished: ((.status // "COMPLETED") | ascii_upcase) != "COMPLETED"
  or ((.state // "") | ascii_upcase | IN("PENDING", "EXPECTED"));
def latest: group_by([.workflowName, .name, .context] | map(. // "") | join("\u0000"))
  | map((map(select(unfinished)) | last) // max_by([.startedAt, .completedAt] | map(. // "") | join(" ")));
. + {links: [
  (if (.ticket.url // "") != "" then {kind: "ticket", label: .ticket.id, detail: (.ticket.title // ""), url: .ticket.url} else empty end),
  (if (.pr.url // "") != "" then
     .pr as $pr | ($pr.statusCheckRollup // [] | latest) as $c
     | [$c[] | select(st as $s | failed | index($s))] as $failed
     | [$c[] | select(st as $s | passed | index($s))] as $passed
     | {kind: "pr", label: "#\($pr.number)", detail: ($pr.title // ""), url: $pr.url},
       ($failed[] | {kind: "failing", label: ([.name, .context] | map(nonempty) | .[0] // "check"), detail: "failing",
                     url: ([.detailsUrl, .targetUrl] | map(nonempty) | .[0] // "\($pr.url)/checks")}),
       (if ($c | length) > 0 then {kind: "checks", label: "Checks", detail: "\($passed | length)/\($c | length) passed",
            url: "\($pr.url)/checks",
            ci: (if ($failed | length) > 0 then "fail" elif ($passed | length) == ($c | length) then "pass" else "pending" end)}
        else empty end),
       {kind: "files", label: "Changed files", detail: "on GitHub", url: "\($pr.url)/files"}
   elif .slug and .branch then
     {kind: "compare", label: "Compare", detail: "\(.base) ← \(.branch)", url: "https://github.com/\(.slug)/compare/\(.base)...\(.branch)"}
   else empty end),
  (if (.dirty // 0) > 0 then {kind: "diff", label: "Uncommitted changes", detail: "\(.dirty) file\(if .dirty > 1 then "s" else "" end)", url: null} else empty end),
  (if .slug and .branch then {kind: "branch", label: .branch, detail: "branch", url: "https://github.com/\(.slug)/tree/\(.branch)"} else empty end)
]}'

# links [--cwd DIR] [--fresh | --max-age N] [--no-status] [--tokens FILE] [--fzf]: the task links
# for DIR's checkout as JSON: {cwd, top, branch, base, slug, dirty, ticket, pr, links: [{kind,
# label, detail, url, ci}]}. The PR is the cached one (any age, so it never waits) unless --fresh
# (ask gh) or --max-age N (ask gh when the cache is older). --no-status skips git status (the
# dirty count). --tokens: a TUI pane's metadata tokens (JSON); their ticket stands in for one
# guessed from the branch name, and their pr_url_<n> PRs are added. --fzf prints the TUI
# picker's "label<TAB>url" lines instead, each url once.
cmd_links() {
    local cwd=$PWD max=-1 status=true fzf=false tokens="{}" top branch remote head base slug="" dirty=0 pr=""
    local ticket_id="" ticket_url="" ticket_title="" ticket_guessed=false facts pr_file pr_updated="" pr_error=""
    while [[ $# -gt 0 ]]; do
        case $1 in
            --cwd) cwd=$2; shift 2 ;;
            --fresh) max=0; shift ;;
            --max-age) max=$2; shift 2 ;;
            --no-status) status=false; shift ;;
            --fzf) fzf=true; shift ;;
            --tokens) tokens=$(cat "$2" 2>/dev/null || echo '{}'); shift 2 ;;
            *) die "unknown option: $1" ;;
        esac
    done
    if top=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null); then
        branch=$(git -C "$top" symbolic-ref --short -q HEAD || true)
        remote=$(git -C "$top" remote get-url origin 2>/dev/null || true)
        [[ "$remote" =~ github\.com[:/]([^/]+/[^/]+)$ ]] && slug=${BASH_REMATCH[1]%.git}
        base=$(default_branch_of "$top")
        [[ "$branch" != "$base" ]] || branch=""
        if [[ "$status" == true ]]; then
            dirty=$(git -C "$top" status --porcelain 2>/dev/null | grep -c . || true)
        fi
        if [[ -n "$branch" ]]; then
            branch_ticket "$top" "$branch"
            [[ -z "$ticket_id" || -n "$ticket_url" ]] || ticket_url="https://linear.app/issue/$ticket_id"
            pr=$(pr_get "$top" "$branch" "$max")
            pr_file=$(pr_cache_file "$top" "$branch")
            [[ -f "$pr_file" ]] && pr_updated=$(stat -c %Y "$pr_file" 2>/dev/null || stat -f %m "$pr_file" 2>/dev/null || true)
            [[ -f "$pr_file.error" ]] && pr_error=$(cat "$pr_file.error")
        fi
    else
        top="" branch="" base=""
    fi
    facts=$(jq -n --arg cwd "$cwd" --arg top "$top" --arg branch "$branch" --arg base "$base" --arg slug "$slug" \
        --argjson dirty "${dirty:-0}" --arg id "$ticket_id" --arg url "$ticket_url" --arg title "$ticket_title" \
        --arg pr "$pr" --argjson guessed "$ticket_guessed" --argjson tokens "$tokens" \
        --arg pr_updated "$pr_updated" --arg pr_error "$pr_error" '
        def opt: if . == "" then null else . end;
        {cwd: $cwd, top: ($top | opt), branch: ($branch | opt), base: ($base | opt), slug: ($slug | opt), dirty: $dirty,
         ticket: (if (($id == "" or $guessed) and ($tokens.linear_url // "") != "") then
                    {id: ($tokens.linear_id // "ticket"), url: $tokens.linear_url, title: ($tokens.linear_title // "")}
                  elif $id == "" then null else {id: $id, url: $url, title: $title} end),
         pr: (if $pr == "" then null else ($pr | fromjson? // null) end),
         pr_updated: (if $pr_updated == "" then null else ($pr_updated | tonumber) end),
         pr_error: ($pr_error | opt)}' | jq -c "$links_jq")
    if [[ "$fzf" != true ]]; then
        printf '%s\n' "$facts"
        return
    fi
    {
        jq -r --arg ticket "$linear_glyph" --arg pr "$i_pr" --arg diff "$i_diff" --arg checks "$i_checks" \
            --arg fail "$i_fail" --arg compare "$i_compare" --arg branch "$i_branch" '
            .pr as $p | .links[] | select(.url != null)
            | ( if .kind == "ticket" then "\($ticket)  \(.label)  \(.detail)"
                elif .kind == "pr" then "\($pr)  \(.label)  \(.detail)" + (
                    [ (if $p.state == "MERGED" then "merged" elif $p.state == "CLOSED" then "closed"
                       elif $p.isDraft then "draft" else empty end),
                      (if $p.state == "OPEN" then {APPROVED: "approved", CHANGES_REQUESTED: "changes requested",
                         REVIEW_REQUIRED: "review required"}[$p.reviewDecision // ""] // empty else empty end) ]
                    | if length > 0 then "  · " + join(" · ") else "" end)
                elif .kind == "failing" then "\($fail)  failing: \(.label)"
                elif .kind == "checks" then "\($checks)  checks  \(.detail)"
                elif .kind == "files" then "\($diff)  changed files"
                elif .kind == "compare" then "\($compare)  compare \(.detail)"
                else "\($branch)  branch \(.label)" end ) + "\t" + .url' <<<"$facts"
        # pr_url_<n>: one token per PR the Claude status line saw (Herdr truncates long token
        # values, so a cut one is dropped).
        jq -r --arg pr "$i_pr" '
            [ to_entries[] | select(.key | startswith("pr_url_")) | .value
              | select(test("/pull/[0-9]+$")) ]
            | unique[] | "\($pr)  #\(split("/") | last)\t\(.)"' <<<"$tokens"
    } | awk -F'\t' 'NF == 2 && $2 != "" && !seen[$2]++'
}

# open [PANE] (prefix+o): every link for the focused task in one picker, the same rows as the
# app's prefix+o (cmd_links): the Linear ticket; the branch's PR, its failing checks, its checks
# and changed files (a compare view before there is a PR); the branch on GitHub; plus PRs the
# Claude status line reported. The picker opens at once on what git knows and the cached PR,
# then gh's answer replaces the rows in place. Enter opens, ctrl-y copies; a single link opens
# straight away when gh has nothing to add.
cmd_open() {
    local ws pane=${1:-} pane_json tokens tokens_file cwd="" rows key choice url out cmd
    if [[ -z "$pane" ]]; then
        ws=$("$herdr_bin" workspace list | jq -r '.result.workspaces[] | select(.focused) | .workspace_id' | head -n1)
        [[ -n "$ws" ]] || fail_open "no focused workspace"
        pane=$("$herdr_bin" pane list --workspace "$ws" | jq -r '[.result.panes[] | select(.focused)][0].pane_id // empty')
        [[ -n "$pane" ]] || fail_open "no focused pane"
    fi
    # Pane tokens first (ticket via herdr-task or the Claude hook, PRs via the status line);
    # the ticket falls back to the workspace, which every agent kind has.
    ws=${ws:-${pane%%:*}}
    pane_json=$("$herdr_bin" pane get "$pane" 2>/dev/null) || pane_json='{}'
    tokens=$(jq -cs '.[1] + .[0]' \
        <(jq -c '.result.pane.tokens // {}' <<<"$pane_json") \
        <("$herdr_bin" workspace get "$ws" | jq -c '.result.workspace.tokens // {}'))
    cwd=$(jq -r '.result.pane.foreground_cwd // .result.pane.cwd // empty' <<<"$pane_json")

    # The tokens go to links in a file, read again by the picker's refresh.
    tokens_file=$(mktemp "${TMPDIR:-/tmp}/herdr-task-tokens.XXXXXX")
    # shellcheck disable=SC2064
    trap "rm -f '$tokens_file'" EXIT
    printf '%s\n' "$tokens" > "$tokens_file"
    rows=$(cmd_links --cwd "${cwd:-.}" --no-status --tokens "$tokens_file" --fzf)
    [[ -n "$rows" ]] || fail_open "no ticket, PR or GitHub branch for pane $pane (start the task with prefix+t)"
    if [[ $(wc -l <<<"$rows") -eq 1 ]] && ! links_can_change "${cwd:-.}"; then
        key="" choice=$rows
    else
        command -v fzf >/dev/null 2>&1 || fail_open "fzf is required to pick between several links"
        printf -v cmd '%q links --cwd %q --fresh --no-status --tokens %q --fzf' "$task_self" "${cwd:-.}" "$tokens_file"
        # shellcheck disable=SC2016
        out=$(fzf --delimiter=$'\t' --with-nth=1 --prompt='Open > ' --expect=ctrl-y --track \
            --header='enter: open   ctrl-y: copy link' \
            --bind "start:reload-sync($cmd)" \
            --preview='u={2}; case "$u" in
                */checks) gh pr checks "${u%/checks}" 2>/dev/null ;;
                */pull/*) gh pr view "${u%/files}" 2>/dev/null | head -n 40 ;;
                *) printf "%s\n" "$u" ;;
            esac' --preview-window='down,50%,wrap' <<<"$rows") || exit 0
        key=$(head -n1 <<<"$out")
        choice=$(sed -n 2p <<<"$out")
        [[ -n "$choice" ]] || exit 0
    fi
    url=${choice#*$'\t'}
    if [[ "$key" == ctrl-y ]]; then
        if printf '%s' "$url" | copy_text; then
            "$herdr_bin" notification show "Link copied" --body "$url" >/dev/null 2>&1 || true
        else
            fail_open "no clipboard command; the link is $url"
        fi
        return
    fi
    open_url "$url"
}

# open_url <url>: the default browser (open on a Mac, xdg-open elsewhere; $HERDR_TASK_OPEN wins).
open_url() {
    if [[ -n "${HERDR_TASK_OPEN:-}" ]]; then
        "$HERDR_TASK_OPEN" "$1"
    elif [[ "$(uname -s)" == Darwin ]]; then
        open "$1"
    else
        xdg-open "$1" >/dev/null 2>&1
    fi
}

# copy_text < text: onto the clipboard (pbcopy, wl-copy or xclip); fails with none of them.
copy_text() {
    if command -v pbcopy >/dev/null 2>&1; then pbcopy
    elif command -v wl-copy >/dev/null 2>&1; then wl-copy
    elif command -v xclip >/dev/null 2>&1; then xclip -selection clipboard
    else cat >/dev/null; return 1
    fi
}

# links_can_change <dir>: whether gh could still add rows (a branch off the base, on GitHub).
links_can_change() {
    local top b remote
    command -v gh >/dev/null 2>&1 || return 1
    top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || return 1
    b=$(git -C "$top" symbolic-ref --short -q HEAD) || return 1
    remote=$(git -C "$top" remote get-url origin 2>/dev/null) || return 1
    [[ "$remote" == *github.com* && "refs/remotes/origin/$b" != "$(git -C "$top" symbolic-ref -q refs/remotes/origin/HEAD)" ]]
}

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

# load_pane <pane>: sets pane_ws and pane_cwd (the foreground process's cwd when Herdr knows it).
load_pane() {
    local info
    info=$("$herdr_bin" pane get "$1" 2>/dev/null) || fail "pane $1 not found"
    pane_ws=$(jq -r '.result.pane.workspace_id // empty' <<<"$info")
    pane_ws=${pane_ws:-${1%%:*}}
    pane_cwd=$(jq -r '.result.pane.foreground_cwd // .result.pane.cwd // empty' <<<"$info")
    [[ -n "$pane_cwd" ]] || fail "no working directory for pane $1"
}

# load_task <pane>: load_pane, then sets repo, branch and base for the pane's task branch.
load_task() {
    load_pane "$1"
    repo=$(git -C "$pane_cwd" rev-parse --show-toplevel 2>/dev/null) || fail "pane $1 is not in a git repository"
    branch=$(git -C "$repo" symbolic-ref --short -q HEAD) || fail "detached HEAD in $repo; check out the task branch"
    if [[ -z "${base:-}" ]]; then
        base=$(default_branch_of "$repo")
    fi
    [[ "$branch" != "$base" ]] || fail "$(basename "$repo") is on $base; run this from a task branch"
}

# Linear link the workspace was tagged with by start or tag.
workspace_ticket_url() {
    "$herdr_bin" workspace get "$1" 2>/dev/null \
        | jq -r '.result.workspace.tokens.linear_url // empty' 2>/dev/null || true
}

split_pane() {
    "$herdr_bin" pane split "$1" --direction "$2" --cwd "$3" --no-focus | jq -re '.result.pane.pane_id'
}
