#!/bin/sh
# Claude Code UserPromptSubmit hook, for task folders in Herdr (TUI or app): asks the agent to
# keep the sidebar's "doing now" line (`herdr-task doing`) current when a prompt changes the
# work. Speaks only while the line is unset; silent outside Herdr, off a branch, or on main.
cat >/dev/null 2>&1 # hook input is not needed
[ "${HERDR_ENV:-}" = "1" ] || [ -n "${HC_TERMINAL_ID:-}" ] || exit 0
[ -x "$HOME/bin/herdr-task" ] || exit 0
b=$(git symbolic-ref --short -q HEAD 2>/dev/null) || exit 0
case "$b" in main | master) exit 0 ;; esac
# Only while the line is unset: a set line is the agent's to update, not a reminder every prompt.
[ -z "$(git config --get "branch.$b.herdr-doing" 2>/dev/null)" ] || exit 0
printf 'This task has no Herdr sidebar line yet. Set one with: ~/bin/herdr-task doing "<4 to 6 words>", and update it if the work changes.\n'
exit 0
