#!/bin/sh
# Claude Code Stop hook: a child session (in the Herdr app, an hc terminal with a parent; in
# Rex, a pane started with `herdr-task child`) that ends a turn without a successful
# `herdr-task report` is blocked once and asked for its phase and result, so its parent reads
# `herdr-task result` / `herdr-task children` instead of scraping its screen. Success is the
# phase_ms report sets last, at or after this turn's prompt.
input=$(cat)
[ -n "${HC_TERMINAL_ID:-}${REX_BLOCK:-}" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
[ -x "$HOME/bin/herdr-task" ] || exit 0
[ "$(printf '%s' "$input" | jq -r '.stop_hook_active // false')" = true ] && exit 0
transcript=$(printf '%s' "$input" | jq -r '.transcript_path // empty')
[ -f "$transcript" ] || exit 0
me=$("$HOME/bin/herdr-task" self --json 2>/dev/null) || exit 0
parent=$(printf '%s' "$me" | jq -r '.parent // empty' 2>/dev/null)
[ -n "$parent" ] || exit 0
# This turn began at the last prompt typed in (a user line that is not a tool result).
began=$(grep '"type":"user"' "$transcript" | grep -v '"tool_result"' | tail -n 1 |
    jq -r '(.timestamp // "") | sub("\\.[0-9]+Z$"; "Z") | (fromdateiso8601? // 0) * 1000' 2>/dev/null)
reported=$(printf '%s' "$me" | jq -r '.phase_ms // 0')
[ "${began:-0}" -gt 0 ] || exit 0
[ "${reported:-0}" -ge "$began" ] 2>/dev/null && exit 0
jq -cn --arg p "$parent" '{decision: "block", reason: "You are a child session of \($p). Before you stop, record your phase and the result your parent should read: `herdr-task report <groom|build|pr|ready|needs-you|done> \"<what you did, the PR, what is left, or the exact question for your parent>\"` (keep it to a few lines; `-` reads it from stdin). Use needs-you when you need a decision, done when the work asked for is finished. If report fails, say so in your reply."}'
exit 0
