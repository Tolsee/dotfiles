#!/bin/sh
# Claude Code UserPromptSubmit hook: a Rex child session (started with `herdr-task child`)
# records that a turn began, since Rex shows no agent status; `herdr-task children` then
# keeps it as working until it reports. Silent and a no-op elsewhere.
cat >/dev/null 2>&1 # hook input is not needed
[ -n "${REX_BLOCK:-}" ] && [ -z "${HC_TERMINAL_ID:-}" ] || exit 0
[ -x "$HOME/bin/herdr-task" ] || exit 0
"$HOME/bin/herdr-task" turn >/dev/null 2>&1 || true
exit 0
