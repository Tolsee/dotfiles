# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across lib/task files
# herdr-task: Child sessions: their verdicts, reports and ending them.
# Sourced by bin/herdr-task, in the order it lists; not run on its own.

# --- Child sessions: their parent agent ends the ones it no longer needs ------------------
# Nothing here ends a child by itself. children reports which look finished, the Claude Stop
# hook (children-stop.sh) and the app sidebar's note put that in front of the parent, and the
# parent decides and runs end-child.

child_idle_min="${HERDR_TASK_CHILD_IDLE:-20}"
child_notes_dir="${XDG_CACHE_HOME:-$HOME/.cache}/herdr-task/child-notes"
child_reports_dir="${XDG_STATE_HOME:-$HOME/.local/state}/herdr-task/reports"

# child_verdict <child terminal JSON from hc get> <parent's checkout>: set the caller's verdict
# to "end: why" (looks finished) or "keep: why", and pr_num to its PR number when it has one.
# A child in a checkout of its own is finished when its PR merged at the tip it still has and
# nothing is uncommitted; a helper in the parent's checkout (or none) when it has sat idle
# past child_idle_min. Working or blocked is never finished.
child_verdict() {
    local t=$1 parent_top=$2 status cwd top b pr state head since now
    verdict="" pr_num=""
    status=$(jq -r '.status | if type == "object" then (.state // "") else (. // "") end' <<<"$t")
    cwd=$(jq -r '.foreground.cwd // .cwd // ""' <<<"$t")
    case "$status" in
        working) verdict="keep: working"; return ;;
        blocked) verdict="keep: waiting on you"; return ;;
    esac
    [[ "$(jq -r '.labels["herdr.phase"] // ""' <<<"$t")" != needs-you ]] || { verdict="keep: needs a decision (see its result)"; return; }
    top=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || true)
    if [[ -n "$top" && "$top" != "$parent_top" ]]; then
        b=$(git -C "$top" symbolic-ref --short -q HEAD || true)
        [[ -n "$b" ]] || { verdict="keep: detached HEAD"; return; }
        # The cache answers at once; one older than five minutes is refreshed in the background.
        pr=$(pr_get "$top" "$b" 300 stale 2>/dev/null || true)
        state=$(jq -r '.state // ""' <<<"$pr" 2>/dev/null || true)
        pr_num=$(jq -r '.number // ""' <<<"$pr" 2>/dev/null || true)
        case "$state" in
            OPEN) verdict="keep: open PR #$pr_num" ;;
            CLOSED) verdict="keep: PR #$pr_num closed unmerged" ;;
            MERGED)
                head=$(jq -r '.headRefOid // ""' <<<"$pr")
                if [[ -n "$head" && "$head" != "$(git -C "$top" rev-parse HEAD 2>/dev/null)" ]]; then
                    verdict="keep: commits after merged PR #$pr_num"
                elif [[ -n "$(git -C "$top" status --porcelain 2>/dev/null)" ]]; then
                    verdict="keep: uncommitted changes"
                else
                    verdict="end: PR #$pr_num merged"
                fi ;;
            *) verdict="keep: no PR yet" ;;
        esac
        return
    fi
    since=$(jq -r '.status_ms // 0' <<<"$t")
    now=$(( $(date +%s) * 1000 ))
    if [[ "$(jq -r '.labels["herdr.phase"] // ""' <<<"$t")" == "done" ]]; then
        verdict="end: reported done"
    elif (( since > 0 && now - since > child_idle_min * 60000 )); then
        verdict="end: idle over ${child_idle_min}m since its last turn"
    else
        verdict="keep: idle under ${child_idle_min}m"
    fi
}

# child_rows <parent address> <hc ls JSON>: one JSON object per live agent child of the parent,
# {address, name, cwd, verdict, pr, phase, result}: result is the first line of its last report.
# Programs (servers, watchers) are not agents and never listed.
child_rows() {
    local parent=$1 terms=$2 ptop addr t
    ptop=$(hc get "$parent" --json 2>/dev/null | jq -r '.foreground.cwd // .cwd // ""' || true)
    ptop=$(git -C "${ptop:-/nonexistent}" rev-parse --show-toplevel 2>/dev/null || true)
    for addr in $(jq -r --arg p "$parent" \
        '.terminals[] | select(.parent == $p and .state == "live" and .agent != null) | .address' <<<"$terms"); do
        t=$(hc get "$addr" --json 2>/dev/null) || continue
        child_verdict "$t" "$ptop"
        jq -c --arg v "$verdict" --arg pr "$pr_num" --arg r "$(head -n1 "$child_reports_dir/$addr.md" 2>/dev/null | cut -c1-160)" \
            '{address, name: (.name // .address), cwd: (.foreground.cwd // .cwd), verdict: $v, pr: $pr,
              phase: (.labels["herdr.phase"] // ""), result: $r}' <<<"$t"
    done
}

# report <phase> [result | -]: a child session records where it is and, with a result, what
# its parent should know (stdin with -). The phase is an hc label on its terminal (so helpers
# sharing a branch each keep their own, and the sidebar shows it); the result replaces the last
# one in a file per terminal, read with `herdr-task result`. Phases: groom, build, pr (PR open,
# being babysat), ready (merge-ready, waiting on a person), needs-you (a decision or answer is
# needed: say which in the result), done (the work asked for is finished).
cmd_report() {
    local phase=${1:-} text=${2:-} me=${HC_TERMINAL_ID:-}
    case "$phase" in
        groom | build | pr | ready | needs-you | done) ;;
        *) die "phase must be one of: groom build pr ready needs-you done" ;;
    esac
    [[ -n "$me" ]] || die "not in an hc terminal"
    command -v hc >/dev/null 2>&1 || die "hc not found"
    [[ "$text" != - ]] || text=$(cat)
    if [[ -n "$text" ]]; then
        mkdir -p "$child_reports_dir"
        printf '%s\n' "$text" > "$child_reports_dir/$me.md.$$" && mv -f "$child_reports_dir/$me.md.$$" "$child_reports_dir/$me.md"
    fi
    hc label "$me" "herdr.phase=$phase" "herdr.phase_ms=$(( $(date +%s) * 1000 ))" >/dev/null || die "hc label failed"
}

# result <T>: the last result child T reported (empty when it never did).
cmd_result() {
    local addr
    command -v hc >/dev/null 2>&1 || die "hc not found"
    addr=$(hc get "${1:?terminal}" --json 2>/dev/null | jq -r '.address // empty') || true
    [[ -n "$addr" ]] || die "no terminal $1"
    cat "$child_reports_dir/$addr.md" 2>/dev/null || true
}

# children [--of T] [--json]: the caller's (or T's) live agent children with a verdict each,
# "end: why" for the ones that look finished. Reads only; end-child ends one.
# children --notify: for every parent, send it one note per child whose PR merged (the app
# sidebar runs this on its timer, so a merge while the parent sits idle still reaches it).
# A working parent gets it on a later run; each child and PR is noted once.
cmd_children() {
    local of=${HC_TERMINAL_ID:-} json="" notify="" terms rows p row addr name pr marker
    while [[ $# -gt 0 ]]; do
        case $1 in
            --of) of=$2; shift 2 ;;
            --json) json=1; shift ;;
            --notify) notify=1; shift ;;
            *) die "unknown option: $1" ;;
        esac
    done
    command -v hc >/dev/null 2>&1 || die "hc not found"
    terms=$(hc ls --json) || die "hc ls failed"
    if [[ -n "$notify" ]]; then
        mkdir -p "$child_notes_dir"
        for p in $(jq -r '[.terminals[] | select(.state == "live" and .agent != null and .parent != null) | .parent] | unique[]' <<<"$terms"); do
            # Mid-turn or waiting on you: the note waits for a later run.
            jq -e --arg p "$p" 'any(.terminals[]; .address == $p and .state == "live" and .agent != null
                and ((.status | if type == "object" then .state else . end) | IN("working", "blocked") | not))' \
                <<<"$terms" >/dev/null || continue
            while IFS= read -r row; do
                [[ "$(jq -r .verdict <<<"$row")" == "end: PR #"* ]] || continue
                addr=$(jq -r .address <<<"$row") name=$(jq -r .name <<<"$row") pr=$(jq -r .pr <<<"$row")
                marker="$child_notes_dir/$addr-$pr"
                [[ -e "$marker" ]] && continue
                hc send "$p" "herdr-task: your child session $name ($addr) looks finished: PR #$pr merged. If you no longer need it, end it with \`herdr-task end-child $name\`; otherwise leave it running." >/dev/null 2>&1 || continue
                : > "$marker"
            done < <(child_rows "$p" "$terms")
        done
        find "$child_notes_dir" -type f -mtime +30 -delete 2>/dev/null || true
        return 0
    fi
    [[ -n "$of" ]] || die "not in an hc terminal; pass --of T"
    of=$(hc get "$of" --json 2>/dev/null | jq -r '.address // empty') || true
    [[ -n "$of" ]] || die "no such terminal"
    rows=$(child_rows "$of" "$terms" | jq -s -c .)
    if [[ -n "$json" ]]; then
        printf '%s\n' "$rows"
    else
        jq -r '.[] | "\(.name) (\(.address))\t\(if .phase != "" then "[\(.phase)] " else "" end)\(.verdict)"
            + (if .result != "" then "\n    \(.result)" else "" end)' <<<"$rows"
    fi
}

# end-child <T>: end a child session (and the sessions it started), remove its finished
# terminal, and when it worked in a checkout of its own, apply prune-worktree's rules to it
# (kept unless clearly merged and clean). From inside a terminal, only your own children.
cmd_end_child() {
    local t=${1:?terminal} info addr name cwd parent ptop top state i
    command -v hc >/dev/null 2>&1 || die "hc not found"
    info=$(hc get "$t" --json 2>/dev/null) || die "no terminal $t"
    addr=$(jq -r .address <<<"$info") name=$(jq -r '.name // .address' <<<"$info")
    cwd=$(jq -r '.foreground.cwd // .cwd // ""' <<<"$info") parent=$(jq -r '.parent // ""' <<<"$info")
    if [[ -n "${HC_TERMINAL_ID:-}" && "$parent" != "$HC_TERMINAL_ID" ]]; then
        die "$name ($addr) is not your child (its parent is ${parent:-none})"
    fi
    ptop=""
    [[ -z "$parent" ]] || ptop=$(git -C "$(hc get "$parent" --json 2>/dev/null | jq -r '.foreground.cwd // .cwd // "/nonexistent"')" rev-parse --show-toplevel 2>/dev/null || true)
    top=$(git -C "${cwd:-/nonexistent}" rev-parse --show-toplevel 2>/dev/null || true)
    if [[ "$(jq -r .state <<<"$info")" == live ]]; then
        hc kill "$addr" >/dev/null || die "hc kill $addr failed"
        for i in $(seq 1 20); do
            state=$(hc get "$addr" --json 2>/dev/null | jq -r '.state // ""')
            [[ "$state" == live ]] || break
            sleep 0.5
        done
    fi
    hc rm "$addr" >/dev/null 2>&1 || note "$addr: hc rm failed, the finished terminal stays in hc ls --all"
    note "ended $name ($addr)"
    if [[ -n "$top" && "$top" != "$ptop" ]]; then
        cmd_prune_worktree "$top"
    fi
}
