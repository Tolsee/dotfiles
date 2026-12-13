# dotfiles

Configs for my machine.

## Install

`./setup` runs each folder's own `install` in turn: `zsh`, `fzf`, `nvim`, `ghostty`, `rex`
(config links), then `task` (the task commands in `~/bin`), `herdr`, `herdr-app`, and the
`ai/` installers. Each one is safe to rerun on its own, and links with `lib/link.sh`: a real
file already in the way is kept once as `<name>.backup`. `./setup --uninstall` removes the
config links.

## AI tooling

All agent-related configuration lives under [`ai/`](ai/README.md): shared
agent rules, Claude defaults, MCP definitions, and reusable skills; the
[layout map](ai/README.md#layout) says what each directory is and what each agent gets.
Run `./setup` to install the shared rules, MCP configuration, and skills. Run
`./ai/skills/install` when you only need to refresh the skills. Work-specific
skills go in the gitignored `ai/private/skills/`.

## Workflow

[`docs/workflow.md`](docs/workflow.md) is the task loop shared by the Herdr TUI, the Herdr app
and Rex: what each key does in which tool, and where a task's facts are stored. Its commands,
modules and Claude hooks live in [`task/`](task/README.md).

## Tests

`./test` runs every check: shellcheck, config parsing, the herdr keymap check, the
`herdr-task` / `herdr-status` tests (fake herdr, no server), the vim-mode fzf defaults, the
aws and mcps tests, the Devin plugin copy check (copies match `ai/skills`), the `ai/private` tracking guard (nothing there may be committed), and `knip` for unused JS and TS (run `npm ci` once first). `./test herdr fzf` runs some. Checks whose tool is missing are
skipped locally; CI (`.github/workflows/test.yml`) installs everything and runs with
`TEST_STRICT=1`, so nothing is skipped there.
