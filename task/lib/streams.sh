# shellcheck shell=bash disable=SC2034,SC2154 # globals are shared across task/lib files
# herdr-task: Streams of work and the sidebar's doing line.
# Sourced by task/bin/herdr-task, in the order it lists; not run on its own.

# --- Streams of work -----------------------------------------------------------------------
# The Herdr app's sidebar groups task spaces by stream. A stream is saved per branch in the
# repository's git config (shared by its worktrees): branch.<b>.herdr-stream (the name) and
# branch.<b>.herdr-stream-source (ticket, jev or hand: who set it, for precedence).

# stream_branch <dir>: DIR's branch; nothing when detached or not a git directory.
stream_branch() {
    git -C "$1" symbolic-ref --short -q HEAD 2>/dev/null || true
}

# stream_set <dir> <name> <source>: hand overwrites anything (an empty name clears it), ticket
# overwrites jev or unset but never hand, jev only fills an unset stream. A refused write is
# a note, not a failure.
stream_set() {
    local dir=$1 name=$2 source=$3 b cur cur_src
    b=$(stream_branch "$dir")
    [[ -n "$b" ]] || { note "no branch in $dir, stream not saved"; return 0; }
    if [[ -z "$name" ]]; then
        if [[ "$source" == hand ]]; then
            git -C "$dir" config --unset-all "branch.$b.herdr-stream" 2>/dev/null || true
            git -C "$dir" config --unset-all "branch.$b.herdr-stream-source" 2>/dev/null || true
        fi
        return 0
    fi
    cur=$(git -C "$dir" config --get "branch.$b.herdr-stream" 2>/dev/null || true)
    cur_src=$(git -C "$dir" config --get "branch.$b.herdr-stream-source" 2>/dev/null || true)
    if [[ -n "$cur" ]]; then
        case "$source" in
            jev) note "$b is already in stream \"$cur\", kept"; return 0 ;;
            ticket) [[ "$cur_src" != hand ]] || { note "$b was filed by hand under \"$cur\", kept"; return 0; } ;;
        esac
    fi
    git -C "$dir" config "branch.$b.herdr-stream" "$name"
    git -C "$dir" config "branch.$b.herdr-stream-source" "$source"
}

# stream <set> <name> [--cwd DIR] [--source ticket|hand|jev]
cmd_stream() {
    local sub=${1:-} name="" cwd=$PWD source=hand have_name=""
    [[ "$sub" == set ]] || die "usage: herdr-task stream set <name> [--cwd DIR] [--source ticket|hand|jev]"
    shift
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --cwd) cwd=${2:?--cwd needs a directory}; shift 2 ;;
            --source) source=${2:?--source needs a value}; shift 2 ;;
            --*) die "unknown option: $1" ;;
            *) [[ -z "$have_name" ]] || die "unexpected argument: $1"; name=$1 have_name=1; shift ;;
        esac
    done
    [[ -n "$have_name" ]] || die "usage: herdr-task stream set <name> [--cwd DIR] [--source ticket|hand|jev]"
    case "$source" in ticket | hand | jev) ;; *) die "unknown source: $source (ticket, hand or jev)" ;; esac
    stream_set "$cwd" "$name" "$source"
}

# doing <text> [--cwd DIR]: what the agent is on now, a few words, on DIR's branch.
cmd_doing() {
    local text="" cwd=$PWD have="" b
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --cwd) cwd=${2:?--cwd needs a directory}; shift 2 ;;
            -[a-z]|--[a-z]*) die "unknown option: $1" ;;
            *) [[ -z "$have" ]] || die "unexpected argument: $1"; text=$1 have=1; shift ;;
        esac
    done
    [[ -n "$have" ]] || die "usage: herdr-task doing <text> [--cwd DIR]"
    b=$(stream_branch "$cwd")
    [[ -n "$b" ]] || die "$cwd is not on a branch"
    text=$(printf '%s' "$text" | tr '\n\t' '  ')
    text=${text:0:80}
    if [[ -z "${text// /}" ]]; then
        git -C "$cwd" config --unset "branch.$b.herdr-doing" 2>/dev/null || true
    else
        git -C "$cwd" config "branch.$b.herdr-doing" "$text"
    fi
}

# related --agent DIR[@SINCE_MS] ...: where a task's Claude sessions (its agent and the helpers
# it started) worked, from their logs under ~/.claude/projects/<DIR with every character other
# than a letter or digit as "-">: each checkout a session's cwd was in (its git top level, first
# seen first) and each PR it opened (pr-link entries, newest first). Logs written to since
# SINCE_MS count; with none, the newest log. grep first: a long session's log is big.
cmd_related() {
    local spec dir since logdir f top newest prs=""
    local -a logs=() folders=() files=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --agent)
                spec=${2:?--agent needs DIR[@SINCE_MS]}; shift 2
                dir=${spec%@*} since=0
                [[ "$spec" == *@* ]] && since=${spec##*@}
                [[ "$since" =~ ^[0-9]+$ ]] || since=0
                logdir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$(printf '%s' "$dir" | sed 's/[^A-Za-z0-9]/-/g')"
                [[ -d "$logdir" ]] || continue
                files=() newest=""
                for f in "$logdir"/*.jsonl; do
                    [[ -f "$f" ]] || continue
                    [[ -z "$newest" || "$f" -nt "$newest" ]] && newest=$f
                    if (( $(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f") * 1000 >= since )); then files+=("$f"); fi
                done
                [[ ${#files[@]} -gt 0 || -z "$newest" ]] || files=("$newest")
                logs+=("${files[@]+"${files[@]}"}") ;;
            *) die "unknown option: $1" ;;
        esac
    done
    [[ ${#logs[@]} -gt 0 ]] || { printf '{"folders":[],"prs":[]}\n'; return 0; }
    while IFS= read -r dir; do
        [[ -d "$dir" ]] || continue
        top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || continue
        [[ " ${folders[*]+"${folders[*]}"} " == *" $top "* ]] || folders+=("$top")
    done < <(grep -ho '"cwd":"[^"]*"' "${logs[@]}" 2>/dev/null | awk '!seen[$0]++' | sed 's/^"cwd":"//; s/"$//')
    prs=$(grep -h '"type":"pr-link"' "${logs[@]}" 2>/dev/null \
        | jq -sc 'sort_by(.timestamp) | reverse | unique_by(.prUrl) | sort_by(.timestamp) | reverse
                  | map({url: .prUrl, number: .prNumber, repo: .prRepository})' 2>/dev/null) || prs="[]"
    jq -nc --argjson prs "${prs:-[]}" '{folders: $ARGS.positional, prs: $prs}' --args "${folders[@]+"${folders[@]}"}"
}

# jev_stream <title> <own-option>: reads existing stream names on stdin and prints
# "choice<TAB>probability" for the likeliest stream of the task titled <title>, <own-option>
# standing for a stream of its own. Silent without TYPESAFE_API_KEY, with HERDR_TASK_JEV=0,
# or when Jev doesn't answer within 3 seconds. Follows jev_rank.
jev_stream() {
    [[ -n "${TYPESAFE_API_KEY:-}" && "${HERDR_TASK_JEV:-1}" != 0 ]] || return 0
    command -v curl >/dev/null 2>&1 || return 0
    local body
    body=$(jq -R -s --arg title "${1:0:500}" --arg own "$2" '
        split("\n") | map(select(. != "")) as $names
        | { model: "jev-latest",
            state: { task: $title },
            questions: { stream: {
                type: "choice",
                instructions: "The task is a piece of work in a git repository. Which stream of work (a group of related tasks) does it belong to? Choose the stream of its own when none of the others fits.",
                criteria: (($names | map({ key: ., value: "Stream \(.)" }) | from_entries)
                           + { ($own): "A stream of its own, none of the others" }) } } }') || return 0
    curl -fsS -m 3 "${TYPESAFE_BASE_URL:-https://api.typesafe.ai}/v1/systemone" \
        -H 'content-type: application/json' -H "authorization: Bearer $TYPESAFE_API_KEY" -d "$body" 2>/dev/null \
        | jq -r '.answers.stream.probabilities // {} | to_entries | sort_by(-.value) | .[0] // empty
                 | "\(.key)\t\(.value)"' 2>/dev/null || true
}

# streams [--jev] --task DIR=TITLE [--task ...]: {"tasks": {DIR: {stream, source, merged}}} for
# the sidebar. merged reads the PR cache, which a background gh refreshes when missing or a day old. --jev files each task with no stream:
# under the existing stream Jev picks with 50% or more, else under its own title (so it is not
# asked again); with no key, Jev off or no answer, it stays unset.
cmd_streams() {
    local jev="" t dir title b top="" stream source merged doing gone result='{"tasks":{}}'
    local -a dirs=() titles=() names=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --jev) jev=1; shift ;;
            --task) [[ "${2:-}" == *=* ]] || die "--task needs DIR=TITLE"; t=$2; dirs+=("${t%%=*}"); titles+=("${t#*=}"); shift 2 ;;
            *) die "unknown option: $1" ;;
        esac
    done
    local i own="A stream of its own" answer pick prob
    if [[ -n "$jev" ]]; then
        for i in "${!dirs[@]}"; do
            b=$(stream_branch "${dirs[$i]}")
            [[ -n "$b" ]] || continue
            stream=$(git -C "${dirs[$i]}" config --get "branch.$b.herdr-stream" 2>/dev/null || true)
            [[ -z "$stream" ]] || names+=("$stream")
        done
        for i in "${!dirs[@]}"; do
            dir=${dirs[$i]} title=${titles[$i]}
            b=$(stream_branch "$dir")
            [[ -n "$b" && -n "$title" ]] || continue
            [[ -z "$(git -C "$dir" config --get "branch.$b.herdr-stream" 2>/dev/null || true)" ]] || continue
            # jev_stream may return without reading stdin: SIGPIPE under pipefail.
            answer=$(printf '%s\n' "${names[@]+"${names[@]}"}" | jev_stream "$title" "$own" || true)
            [[ -n "$answer" ]] || continue
            pick=${answer%%$'\t'*} prob=${answer#*$'\t'}
            if [[ "$pick" != "$own" && -n "$pick" ]] && awk -v p="$prob" 'BEGIN { exit !(p >= 0.5) }'; then
                stream_set "$dir" "$pick" jev
            else
                stream_set "$dir" "$title" jev
                names+=("$title")
            fi
        done
    fi
    for i in "${!dirs[@]}"; do
        dir=${dirs[$i]}
        b=$(stream_branch "$dir")
        stream="" source="" merged=false doing="" gone=false
        [[ -d "$dir" ]] || gone=true
        if [[ -n "$b" ]]; then
            doing=$(git -C "$dir" config --get "branch.$b.herdr-doing" 2>/dev/null || true)
            stream=$(git -C "$dir" config --get "branch.$b.herdr-stream" 2>/dev/null || true)
            source=$(git -C "$dir" config --get "branch.$b.herdr-stream-source" 2>/dev/null || true)
            top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true)
            # The PR cache answers at once; a missing or day-old one is refreshed from gh in the
            # background for the next read (a merged PR stays merged, so an old answer is fine).
            if [[ -n "$top" ]] && [[ "$(pr_get "$top" "$b" 86400 stale | jq -r '.state // ""' 2>/dev/null || true)" == MERGED ]]; then
                merged=true
            fi
        fi
        result=$(jq -c --arg d "$dir" --arg s "$stream" --arg src "$source" --argjson m "$merged" \
            --arg now "$doing" --argjson g "$gone" \
            '.tasks[$d] = {stream: $s, source: $src, merged: $m, doing: $now, gone: $g}' <<<"$result")
    done
    printf '%s\n' "$result"
}
