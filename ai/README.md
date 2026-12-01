# AI tooling

This directory is the single source of truth for AI-agent configuration.

## Layout

```
ai/
  agents/        SHARED rules for all agents (AGENTS.md, aws-agent-rules.md) and the rules installer; not per-agent config
  claude/        Claude Code only: CLAUDE.md, RTK.md, settings defaults, hooks, subagents, Claude-only skills
  codex/         Codex only: instructions and the review-only Codex config
  skills/        shared skills for every agent, plus their installer and upstream allowlist
  mcps/          shared MCP server definitions and installer
  aws/           AWS profiles, MCP access and selected Agent Toolkit skills
  hex/           Hex (voice dictation) install and vocabulary
  devin-plugin/  the shared skills packaged as a Devin plugin (committed copies, see its README)
  private/       gitignored, work-specific material (skills/); never committed
```

`agents/` is not an agent: it holds the one set of rules every agent reads.
`claude/` and `codex/` hold what only that agent gets.

## What each agent gets

Read from the installers as they work today (`agents/install`, `mcps/install`,
`skills/install`, `devin-plugin/install`).

| Agent | Rules | Skills | MCPs | Settings |
| --- | --- | --- | --- | --- |
| Claude Code | `~/.claude/CLAUDE.md` and `RTK.md` symlinked from `claude/` (CLAUDE.md imports `agents/AGENTS.md`) | shared skills, plus Claude-only skills from `claude/skills`, plus subagents (`claude/agents`) | `~/.claude.json`, except servers the Datadog plugin already provides | `claude/settings.defaults.json` merged into `~/.claude/settings.json`, hooks, statusline, `~/.codex-review` |
| Codex | pointer lines in `~/.codex/AGENTS.md` to `agents/AGENTS.md` and `codex/AGENTS.md` (only if `~/.codex` exists) | shared skills | `~/.codex/config.toml` | review-only config in `~/.codex-review` |
| Antigravity/Gemini | import line in `~/.gemini/GEMINI.md` to `agents/AGENTS.md` (only if `~/.gemini` exists) | shared skills (plus symlinks into `~/.gemini/antigravity/skills`) | `~/.gemini/config/mcp_config.json` | none |
| Devin | pointer line in `~/.config/devin/AGENTS.md` to `agents/AGENTS.md`, only when `devin` is passed to `agents/install` (not a default) | shared skills via `skills/install`, and the plugin (`babysit-pr`, `writing-release-posts`) | none | none |

## Install

- `./setup` (repo root) installs everything: Hex, global MCP servers, agent rules,
  skills and the Devin plugin, next to the non-AI parts.
- `./ai/agents/install [agent...]` rules and per-agent files. Targets: `claude-code`,
  `antigravity`, `codex`, `devin`. Default (no args, no `AGENTS`): `claude-code antigravity codex`.
- `./ai/mcps/install [agent...]` MCP servers. Targets: `claude-code`, `antigravity`,
  `codex`; same default. `AGENTS="codex" ./ai/mcps/install` also works.
- `./ai/skills/install [agent...]` skills, via the `skills` CLI. Default:
  `claude-code codex antigravity devin cursor`. `AGENTS="claude-code codex"` also works.
  `./ai/skills/update` updates the upstream skills from the allowlist.
- `./ai/devin-plugin/install [-y]` syncs the plugin copies and installs it into Devin.
- `./ai/hex/install` Hex.

## Public vs private

This repo is public: no employer names, ticket prefixes or internal URLs in any
file. Work-specific skills go in `ai/private/skills/`, which is gitignored and
installed by `ai/skills/install` when it exists. `./test private` fails if
anything under `ai/private` is tracked.

## Adding things

Add a skill: create `ai/skills/<name>/SKILL.md` and run `./ai/skills/install`. To
also ship it in the Devin plugin, add it to `SKILLS` in `devin-plugin/sync`, bump the
plugin `version`, and sync. Claude-only skills go in `claude/skills/` instead.
A work-specific skill goes in `private/skills/<name>/`.

Add an agent target: add its name to the `case` list in `agents/install` and add a block
for its rules file; add a branch in the `agents.forEach` in `mcps/install` if it has an
MCP config; add its `skills` CLI agent id to the default list in `skills/install`
(and a discovery-directory symlink there if the CLI skips it); update the table above.

## Follow-ups not done yet

- Rename `ai/agents` to `ai/shared` (needs a re-run of `./setup`, because agent global
  config holds pointer lines to the old path).
- One `ai/install` entry point.
- Per-agent install directories.
- Skills scoped per agent via frontmatter.
- Generate the Devin plugin instead of committing copies.
- Move the assessment note (`herdr-assessment.md`) into `ai/docs`.

## Other notes

Follow [AWS setup](aws/README.md) for account-specific aws-vault agent profiles,
reduced-permission MCP access, and selected skills across detected agents.

Codex's MCP recovery rule starts the matching OAuth or documented CLI login
after an explicit authentication failure; you complete the browser flow.
Servers using API keys or client-managed authentication receive the appropriate
credential-manager or client UI instructions. Start a new Codex session after
installing the rule.

The `claude-code` and `codex` targets also set up `~/.codex-review`: a Codex
home with a cheaper config (medium effort, standard tier) that shares the main
login. Agents run local reviews with `~/.codex-review/codex-review`, which wraps
the Codex Claude Code plugin's native review; interactive Codex is unchanged.
The wrapper runs node through its PATH symlink rather than the versioned
Homebrew Cellar path (`stable-execpath.mjs`), so `brew upgrade node` mid-review
cannot strand the broker spawn, and it reaps review brokers left orphaned or
running on a deleted node binary.

## Model routing

The Claude Code main session stays on Opus; subagents run on haiku or sonnet
without anyone remembering `/delegate`. Four layers, each covering the one
before it failing:

1. **CLAUDE.md, Model routing**: the always-loaded table that tells the main
   session which agent takes which work.
2. **`claude/agents/*.md`**: every agent pins `model: haiku` or `sonnet`
   (`Explore` overrides the built-in, which otherwise inherits Opus) and is
   barred from spawning agents. `./test claude` fails on an agent without one.
3. **jev-model-router** (`claude/skills/jev-model-router`): an `agent.spawn` mod.
   Pinned types keep their model, an explicit opus ask is capped to it;
   `general-purpose`, `claude` and `Plan` start at sonnet and Jev may move them
   to haiku (or to opus for a risky task). A description starting with `[opus]`
   is the explicit way up. No `TYPESAFE_API_KEY` means agent-type routing only.
   Each decision is one `[jev-model-router]` line in the transcript.
4. **settings.defaults.json `env`**: `CLAUDE_CODE_SUBAGENT_MODEL=sonnet` for any
   spawn nothing else priced (also with the mod off, e.g. `--safe-mode`),
   `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=1` so subagents cannot spawn (no
   delegation loops), and `Agent(fork)` denied because a fork always runs on
   the main model.

`CLAUDE_CODE_DISABLE_ADVISOR_TOOL=1` turns off the Opus advisor: on an Opus main
session it was a second Opus re-reading the whole transcript, uncached, at every
checkpoint. The settings merge only adds keys, so to undo any of these delete the
entry from `~/.claude/settings.json` itself, not only from the defaults.

Check it worked with `/usage` after a day: the token bulk of delegated work
should sit under Haiku and Sonnet.
