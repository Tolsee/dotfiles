# Task workflow

One ticket, one branch, one worktree, one agent: the loop behind Herdr's and Rex's task keys
(`docs/workflow.md` describes it end to end). This folder holds everything the loop runs.

| Path | What |
|---|---|
| `bin/herdr-task` | the task CLI for the Herdr TUI and desktop app (usage and dispatch; `--help`) |
| `bin/rex-task` | the Rex counterpart; it calls `herdr-task` for everything not Rex-specific |
| `bin/herdr-status`, `bin/herdr-sessionizer` | Herdr's status-bar segment and project picker |
| `lib/` | `herdr-task`'s commands, one file per area (`common`, `ticket`, `repo`, `start`, `prune`, `children`, `links`, `tui`, `app`, `streams`), sourced in that order |
| `hooks/` | the Claude Code hooks that drive it: sidebar line and pane tokens, child-session reports and cleanup, the PR watch, Rex pane and resume |
| `tests/` | `herdr-task` and `herdr-status` against a fake herdr, hc, rex and gh (`./test herdr`) |

`./task/install` links the commands into `~/bin` (`./setup` and `./herdr/install` run it).
`./ai/agents/install claude-code` links `hooks/` into `~/.claude/hooks` and merges the settings
that run them. Both link into this checkout, so the commands and hooks follow whatever branch
it has checked out.
