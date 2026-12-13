# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across task/lib files
# herdr-task: Child sessions: their verdicts, reports and ending them.
# Sourced by task/bin/herdr-task, in the order it lists; not run on its own.

# --- Child sessions: their parent agent ends the ones it no longer needs ------------------
# Nothing here ends a child by itself. children reports which look finished, the Claude Stop
# hook (children-stop.sh) and the app sidebar's note put that in front of the parent, and the
# parent decides and runs end-child.

child_idle_min="${HERDR_TASK_CHILD_IDLE:-20}"
child_notes_dir="${XDG_CACHE_HOME:-$HOME/.cache}/herdr-task/child-notes"
child_reports_dir="${XDG_STATE_HOME:-$HOME/.local/state}/herdr-task/reports"
# One JSON file per child: {backend, id, parent, name, cwd, phase, phase_ms, turn_ms, seq}.
# Rex has no parent link, phase label or agent status of its own, so for Rex children this
# file is the record; hc children get phase and phase_ms here too (the hc label stays, for
# the app sidebar).
child_state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/herdr-task/children"
empty_json="{}"

# --- Terminal backends: hc (the Herdr desktop app) and Rex --------------------------------
# The rest of this file talks to terminals only through be_* below, which take the backend
# first. A terminal's JSON always has hc's shape: address, name, parent, cwd, foreground.cwd,
# state, agent, status, status_ms and labels["herdr.phase"].

# be_kind: hc in the Herdr app, rex in Rex, else hc when it is installed (the app's mods run
# herdr-task outside any terminal), else nothing.
be_kind() {
    if [[ -n "${HC_TERMINAL_ID:-}" ]]; then echo hc
    elif [[ -n "${REX_BLOCK:-}" ]]; then echo rex
    elif command -v hc >/dev/null 2>&1; then echo hc
    fi
}
be_self() { printf '%s' "${HC_TERMINAL_ID:-${REX_BLOCK:-}}"; }
# be_need <kind>: die unless its CLI is there.
be_need() {
    case "$1" in
        hc) command -v hc >/dev/null 2>&1 || die "hc not found" ;;
        rex) rex_find || die "rex not found" ;;
        *) die "not in a Herdr app or Rex terminal" ;;
    esac
}
rex_find() {
    [[ -z "${rex_bin:-}" ]] || return 0
    local mac="$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
    rex_bin=$(command -v rex || true)
    [[ -n "$rex_bin" || ! -x "$mac" ]] || rex_bin=$mac
    [[ -n "$rex_bin" ]]
}
child_key() { printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_'; }
child_state() { cat "$child_state_dir/$(child_key "$1").json" 2>/dev/null || true; }
# child_state_set <id> [jq options] <filter>: update a child's state file atomically.
child_state_set() {
    local f cur
    f="$child_state_dir/$(child_key "$1").json"
    shift
    mkdir -p "$child_state_dir"
    cur=$(cat "$f" 2>/dev/null || true)
    jq -c "$@" <<<"${cur:-$empty_json}" > "$f.$$" && mv -f "$f.$$" "$f"
}
now_ms() { printf '%s' "$(( $(date +%s) * 1000 ))"; }

# rex_get <block>: the block as hc-shaped JSON; fails when the block is gone. Status comes
# from the child's own turns: working after a prompt it has not yet reported on, else done.
# Turns and reports are ordered by a counter in the state file (seq), not by the clock, whose
# one-second steps cannot order a prompt that follows a report within the same second.
rex_get() {
    local id=$1 proc st
    proc=$("$rex_bin" block call -s "$id" -b "$id" process 2>/dev/null) || return 1
    [[ -n "$proc" ]] || return 1
    st=$(child_state "$id")
    jq -c --arg id "$id" --argjson p "$proc" '
        ($p.foreground // $p.child // {}) as $fg
        | ([$fg.name, $fg.argv0, $fg.invoked_path, $fg.path] | map((. // "") | split("/") | last)
            | map(select(. == "claude" or . == "codex")) | first) as $agent
        | (.phase_ms // 0) as $pm
        | {address: $id, name: (.name // $id), parent: (.parent // null), cwd: (.cwd // $fg.cwd // ""),
           foreground: {cwd: ($fg.cwd // .cwd // "")}, state: "live", agent: $agent,
           status: (if (.turn_seq // 0) > (.phase_seq // 0) then "working" else "done" end), status_ms: $pm,
           labels: {"herdr.phase": (.phase // ""), "herdr.phase_ms": ($pm | tostring)}}' <<<"${st:-$empty_json}"
}

be_get() {
    case "$1" in
        hc) hc get "$2" --json 2>/dev/null ;;
        rex) rex_get "$2" ;;
    esac
}
# be_children <kind> <parent>: the ids of the parent's live children; for hc only agents
# (hc ls knows a terminal's agent, hc get does not).
be_children() {
    local f
    case "$1" in
        hc) hc ls --json 2>/dev/null | jq -r --arg p "$2" '.terminals[] | select(.parent == $p and .state == "live" and .agent != null) | .address' ;;
        rex)
            for f in "$child_state_dir"/*.json; do
                [[ -e "$f" ]] || continue
                jq -r --arg p "$2" 'select(.parent == $p and .backend == "rex") | .id' "$f" 2>/dev/null || true
            done ;;
    esac
}
# be_resolve <kind> <name or id>: the child's id. In Rex a name is looked up among the
# caller's children.
be_resolve() {
    local f
    case "$1" in
        hc) hc get "$2" --json 2>/dev/null | jq -r '.address // empty' ;;
        rex)
            if [[ -e "$child_state_dir/$(child_key "$2").json" ]]; then printf '%s\n' "$2"; return; fi
            for f in "$child_state_dir"/*.json; do
                [[ -e "$f" ]] || continue
                jq -r --arg n "$2" --arg p "$(be_self)" 'select(.backend == "rex" and .name == $n and .parent == $p) | .id' "$f" 2>/dev/null
            done | head -n1 ;;
    esac
}
be_send() {
    case "$1" in
        hc) hc send "$2" "$3" >/dev/null 2>&1 ;;
        rex) "$rex_bin" send --submit -s "$2" -b "$2" "$3" >/dev/null 2>&1 ;;
    esac
}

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

# child_rows <kind> <parent>: one JSON object per live agent child of the parent,
# {address, name, cwd, verdict, pr, phase, result}: result is the first line of its last report.
# Programs (servers, watchers) are not agents and never listed.
child_rows() {
    local kind=$1 parent=$2 ptop id t
    ptop=$(be_get "$kind" "$parent" | jq -r '.foreground.cwd // .cwd // ""' 2>/dev/null || true)
    ptop=$(git -C "${ptop:-/nonexistent}" rev-parse --show-toplevel 2>/dev/null || true)
    for id in $(be_children "$kind" "$parent"); do
        t=$(be_get "$kind" "$id") || continue
        [[ "$kind" == hc ]] || jq -e '.agent != null' <<<"$t" >/dev/null 2>&1 || continue
        child_verdict "$t" "$ptop"
        jq -c --arg v "$verdict" --arg pr "$pr_num" --arg r "$(head -n1 "$child_reports_dir/$(child_key "$id").md" 2>/dev/null | cut -c1-160)" \
            '{address, name: (.name // .address), cwd: (.foreground.cwd // .cwd), verdict: $v, pr: $pr,
              phase: (.labels["herdr.phase"] // ""), result: $r}' <<<"$t"
    done
}

# child <name> [--cwd DIR] [--] <command...>: start a child session of this one (in Rex, a
# pane to the right; in the Herdr app, a background terminal under this one) and print its id.
# The parent link is what makes report, children, result and end-child work in Rex.
cmd_child() {
    local name=${1:-} cwd="" kind me out id
    [[ -n "$name" && "$name" != -* ]] || die "usage: herdr-task child <name> [--cwd DIR] [--] <command...>"
    shift
    while [[ $# -gt 0 ]]; do
        case $1 in
            --cwd) cwd=$2; shift 2 ;;
            --) shift; break ;;
            *) break ;;
        esac
    done
    [[ $# -gt 0 ]] || die "no command to run"
    kind=$(be_kind) me=$(be_self)
    [[ -n "$me" ]] || die "not in a Herdr app or Rex terminal"
    be_need "$kind"
    case "$kind" in
        hc)
            out=$(hc run --bg --name "$name" ${cwd:+--cwd "$cwd"} "$@") || die "hc run failed"
            id=$(hc get "$name" --json 2>/dev/null | jq -r '.address // empty') || true
            id=${id:-$out} ;;
        rex)
            out=$("$rex_bin" split -s "$me" -b "$me" --split=right --focus=false ${cwd:+-c "$cwd"} --label "$name" --json -- "$@") \
                || die "rex split failed"
            id=$(jq -r '.block_ids[0] // empty' <<<"$out")
            [[ -n "$id" ]] || die "rex split did not report the new pane" ;;
    esac
    child_state_set "$id" --arg b "$kind" --arg id "$id" --arg p "$me" --arg n "$name" --arg c "${cwd:-$PWD}" \
        '.backend = $b | .id = $id | .parent = $p | .name = $n | .cwd = $c'
    printf '%s\n' "$id"
}

# self [--json]: this session's backend, id, parent and last reported phase (parent empty
# when it is not a child). The child Stop hook reads it.
cmd_self() {
    local kind me t st
    kind=$(be_kind) me=$(be_self)
    [[ -n "$me" ]] || die "not in a Herdr app or Rex terminal"
    be_need "$kind"
    st=$(child_state "$me")
    case "$kind" in
        hc)
            t=$(hc get "$me" --json 2>/dev/null) || die "no terminal $me"
            jq -c --arg k hc '{backend: $k, id: .address, parent: (.parent // ""), phase: (.labels["herdr.phase"] // ""),
                phase_ms: ((.labels["herdr.phase_ms"] // "0") | tonumber? // 0)}' <<<"$t" ;;
        rex)
            jq -c --arg k rex --arg id "$me" '{backend: $k, id: $id, parent: (.parent // ""), phase: (.phase // ""),
                phase_ms: (.phase_ms // 0)}' <<<"${st:-$empty_json}" ;;
    esac
}

# turn: a Rex child records that a turn began (Rex shows no agent status; the
# UserPromptSubmit hook child-turn.sh runs this). Elsewhere it does nothing.
cmd_turn() {
    local me
    [[ "$(be_kind)" == rex ]] || return 0
    me=$(be_self)
    [[ -n "$(child_state "$me" | jq -r '.parent // empty' 2>/dev/null)" ]] || return 0
    child_state_set "$me" --argjson t "$(now_ms)" '.seq = ((.seq // 0) + 1) | .turn_seq = .seq | .turn_ms = $t'
}

# report <phase> [result | -]: a child session records where it is and, with a result, what
# its parent should know (stdin with -). The result replaces the last one in a file per
# terminal, read with `herdr-task result`; the phase goes in the child's state file (and, in
# the Herdr app, an hc label the sidebar shows, set last as the success marker). Phases: groom,
# build, pr (PR open, being babysat), ready (merge-ready, waiting on a person), needs-you (a
# decision or answer is needed: say which in the result), done (the work asked for is
# finished). In Rex, ready, needs-you and done also go to the parent as a prompt, since Rex
# does not wake a parent when its child stops.
cmd_report() {
    local phase=${1:-} text=${2:-} kind me parent now f
    case "$phase" in
        groom | build | pr | ready | needs-you | done) ;;
        *) die "phase must be one of: groom build pr ready needs-you done" ;;
    esac
    kind=$(be_kind) me=$(be_self)
    [[ -n "$me" ]] || die "not in a Herdr app or Rex terminal"
    be_need "$kind"
    if [[ "$kind" == rex ]]; then
        parent=$(child_state "$me" | jq -r '.parent // empty' 2>/dev/null)
        [[ -n "$parent" ]] || die "not a child session (start one with herdr-task child)"
    fi
    [[ "$text" != - ]] || text=$(cat)
    if [[ -n "$text" ]]; then
        mkdir -p "$child_reports_dir"
        f="$child_reports_dir/$(child_key "$me").md"
        printf '%s\n' "$text" > "$f.$$" && mv -f "$f.$$" "$f"
    fi
    now=$(now_ms)
    child_state_set "$me" --arg p "$phase" --argjson t "$now" '.seq = ((.seq // 0) + 1) | .phase_seq = .seq | .phase = $p | .phase_ms = $t'
    case "$kind" in
        hc) hc label "$me" "herdr.phase=$phase" "herdr.phase_ms=$now" >/dev/null || die "hc label failed" ;;
        rex)
            case "$phase" in
                ready | needs-you | done)
                    be_send rex "$parent" "herdr-task: your child session $(child_state "$me" | jq -r '.name // empty') ($me) reported $phase: $(head -n1 <<<"$text" | cut -c1-160). Read it with \`herdr-task result $me\`." \
                        || note "could not tell the parent $parent" ;;
            esac ;;
    esac
}

# result <T>: the last result child T (a name or id) reported (empty when it never did).
cmd_result() {
    local kind id
    kind=$(be_kind)
    be_need "$kind"
    id=$(be_resolve "$kind" "${1:?terminal}") || true
    [[ -n "$id" ]] || die "no terminal $1"
    cat "$child_reports_dir/$(child_key "$id").md" 2>/dev/null || true
}

# children [--of T] [--json]: the caller's (or T's) live agent children with a verdict each,
# "end: why" for the ones that look finished. Reads only; end-child ends one.
# children --notify (the Herdr app): for every parent, send it one note per child whose PR
# merged (the app sidebar runs this on its timer, so a merge while the parent sits idle still
# reaches it). A working parent gets it on a later run; each child and PR is noted once.
cmd_children() {
    local kind of json="" notify="" terms rows p row addr name pr marker
    kind=$(be_kind) of=$(be_self)
    while [[ $# -gt 0 ]]; do
        case $1 in
            --of) of=$2; shift 2 ;;
            --json) json=1; shift ;;
            --notify) notify=1; shift ;;
            *) die "unknown option: $1" ;;
        esac
    done
    be_need "$kind"
    if [[ -n "$notify" ]]; then
        [[ "$kind" == hc ]] || return 0
        terms=$(hc ls --json) || die "hc ls failed"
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
                be_send hc "$p" "herdr-task: your child session $name ($addr) looks finished: PR #$pr merged. If you no longer need it, end it with \`herdr-task end-child $name\`; otherwise leave it running." || continue
                : > "$marker"
            done < <(child_rows hc "$p")
        done
        find "$child_notes_dir" -type f -mtime +30 -delete 2>/dev/null || true
        return 0
    fi
    [[ -n "$of" ]] || die "not in a Herdr app or Rex terminal; pass --of T"
    if [[ "$kind" == hc ]]; then
        of=$(be_resolve hc "$of") || true
        [[ -n "$of" ]] || die "no such terminal"
    fi
    rows=$(child_rows "$kind" "$of" | jq -s -c .)
    if [[ -n "$json" ]]; then
        printf '%s\n' "$rows"
    else
        jq -r '.[] | "\(.name) (\(.address))\t\(if .phase != "" then "[\(.phase)] " else "" end)\(.verdict)"
            + (if .result != "" then "\n    \(.result)" else "" end)' <<<"$rows"
    fi
}

# rex_close_tree <block> [state]: close a Rex child and, first, the children it started (Rex
# panes have no parent of their own to take them down), forgetting each one.
rex_close_tree() {
    local id=$1 state=${2:-live} kid
    for kid in $(be_children rex "$id"); do
        rex_close_tree "$kid" "$(rex_get "$kid" >/dev/null && echo live || echo gone)"
        rm -f "$child_state_dir/$(child_key "$kid").json"
    done
    [[ "$state" == live ]] || return 0
    "$rex_bin" block close -s "$id" "$id" >/dev/null 2>&1 || die "rex block close $id failed"
}

# end-child <T>: end a child session (and the sessions it started), remove its finished
# terminal, and when it worked in a checkout of its own, apply prune-worktree's rules to it
# (kept unless clearly merged and clean). From inside a terminal, only your own children.
cmd_end_child() {
    local kind id info addr name cwd parent ptop top state i
    kind=$(be_kind)
    be_need "$kind"
    id=$(be_resolve "$kind" "${1:?terminal}") || true
    [[ -n "$id" ]] || die "no terminal $1"
    if [[ "$kind" == hc ]]; then
        info=$(hc get "$id" --json 2>/dev/null) || die "no terminal $1"
    else
        info=$(rex_get "$id") || info=$(child_state "$id" | jq -c '{address: .id, name, parent, cwd, state: "gone"}')
    fi
    addr=$(jq -r .address <<<"$info") name=$(jq -r '.name // .address' <<<"$info")
    cwd=$(jq -r '.foreground.cwd // .cwd // ""' <<<"$info") parent=$(jq -r '.parent // ""' <<<"$info")
    if [[ -n "$(be_self)" && "$parent" != "$(be_self)" ]]; then
        die "$name ($addr) is not your child (its parent is ${parent:-none})"
    fi
    ptop=""
    [[ -z "$parent" ]] || ptop=$(git -C "$(be_get "$kind" "$parent" | jq -r '.foreground.cwd // .cwd // "/nonexistent"' 2>/dev/null || echo /nonexistent)" rev-parse --show-toplevel 2>/dev/null || true)
    top=$(git -C "${cwd:-/nonexistent}" rev-parse --show-toplevel 2>/dev/null || true)
    case "$kind" in
        hc)
            if [[ "$(jq -r .state <<<"$info")" == live ]]; then
                hc kill "$addr" >/dev/null || die "hc kill $addr failed"
                for i in $(seq 1 20); do
                    state=$(hc get "$addr" --json 2>/dev/null | jq -r '.state // ""')
                    [[ "$state" == live ]] || break
                    sleep 0.5
                done
            fi
            hc rm "$addr" >/dev/null 2>&1 || note "$addr: hc rm failed, the finished terminal stays in hc ls --all" ;;
        rex) rex_close_tree "$addr" "$(jq -r .state <<<"$info")" ;;
    esac
    rm -f "$child_state_dir/$(child_key "$addr").json"
    note "ended $name ($addr)"
    if [[ -n "$top" && "$top" != "$ptop" ]]; then
        cmd_prune_worktree "$top"
    fi
}
