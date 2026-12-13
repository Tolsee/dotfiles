#!/bin/sh
# Claude Code Stop hook: a parent agent whose child sessions (hc or Rex) look finished (`herdr-task
# children`: its PR merged, or a same-checkout helper idle a while) is blocked once per set of
# them and asked to end the ones it no longer needs. The parent decides; nothing ends here.
input=$(cat)
[ -n "${HC_TERMINAL_ID:-}${REX_BLOCK:-}" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
[ -x "$HOME/bin/herdr-task" ] || exit 0
[ "$(printf '%s' "$input" | jq -r '.stop_hook_active // false')" = true ] && exit 0
sid=$(printf '%s' "$input" | jq -r '.session_id // empty')
[ -n "$sid" ] || exit 0
kids=$("$HOME/bin/herdr-task" children --json 2>/dev/null) || exit 0
ends=$(printf '%s' "$kids" | jq -r '[.[] | select(.verdict | startswith("end: ")) | "\(.name) (\(.address)): \(.verdict | ltrimstr("end: "))"] | join("; ")' 2>/dev/null) || exit 0
[ -n "$ends" ] || exit 0
marker="${TMPDIR:-/tmp}/children-stop-$sid-$(printf '%s' "$ends" | cksum | cut -d' ' -f1)"
[ -e "$marker" ] && exit 0
: > "$marker"
jq -cn --arg e "$ends" '{decision: "block", reason: "Your child sessions that look finished: \($e). End each one you no longer need with `herdr-task end-child <name>` (it also removes a merged worktree); keep any you still need and say why."}'
exit 0
