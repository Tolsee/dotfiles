# Global Agent Rules

Shared by all coding agents (Claude Code, Codex, Antigravity/Gemini). Source of truth: `~/dev/dotfiles/ai/agents/AGENTS.md`.

## Communication

- Be concise and blunt. Precision and brevity over grammar and completeness.
- Never open with agreement or flattery ("You're absolutely right"), and never judge whether my prompt is correct or incorrect.
- Ask clarifying questions only when the request is genuinely ambiguous — then ask 2-4, as multiple-choice options, before starting. Otherwise act immediately.
- Never use em dashes in anything written for me: chat, docs, PR text, commit messages, UI copy. Use a comma, colon, period, or parentheses instead.

## Scope

- Asked for a plan → deliver only the plan. Do not start implementing.
- Asked to run tests → run them directly. Do not spend time exploring the codebase for the test command.

## Delegation

- Main session only. A subagent (anything spawned by the Agent tool or a workflow) reads, greps and fetches directly and never spawns another agent; it reports and stops.
- In the main session, delegate when it pays: bulky output that would flood your context (logs, long fetches, wide repo sweeps), independent pieces that can run in parallel, or a large decided change. Use the cheap models in the harness's routing table (Claude Code: Model routing in `~/.claude/CLAUDE.md`). Otherwise work directly; the main session keeps judgment either way.
- Subagent briefs are bounded: the exact question, the shape and length cap of the answer, and a stop condition ("report what you found after N files" or "give up after two failed fetches"). One dispatch per question; a subagent that fails, stalls or comes back empty is not re-dispatched, the main session does that lookup itself. Haiku for mechanical sweeps only; anything needing judgment goes to sonnet.

## Code Changes

- Debug the root cause before fixing. Never change a test to make it pass without understanding why it fails.
- For structural changes (new config fields, service configs), match where existing code nests such things — do not assume top-level placement.

## Pull Requests

- Before opening a PR, run a local Codex review on the branch diff and address its findings first, so review bots and humans see the cleaned-up version. In Claude Code run `~/.codex-review/codex-review --wait --base <base> --scope branch`: it wraps the Codex plugin's native review with a cheaper review-only config. Do not call `/codex:review` (it cannot be self-invoked) or the plugin's `codex-companion.mjs` directly (that uses interactive Codex's config). Other agents use their native Codex review (Codex's `/review`).
- Before a later push to the PR, run it again only when the push adds substantive new logic. Skip it for review-comment fixes, renames, test, doc or config tweaks and rebases; the PR's review bots cover those. At most three local Codex reviews per PR.
- Only the main session runs the local Codex review. Subagents never run it.
- After finishing an implementation task, push, open the PR, and babysit it to merge-ready (watch CI, address bot and human review, keep rebased) without asking. Never merge or self-approve.
- After pushing a fix for a bot reviewer's comment, re-trigger that bot (`@codex review`, `@cursor review`, `@coderabbitai review`; Devin re-reviews on push and has no working mention trigger) as an in-thread reply to one of its existing threads, never a top-level PR comment, and wait for its re-review of current HEAD before resolving the thread or declaring merge-ready.
- When design or behavior changes mid-PR, update the PR description in the same push; a stale description makes reviewers flag the new code as contradicting the stated model.
- Write PR bodies with a quoted heredoc (`<<'EOF'`); never backslash-escape backticks (they render literally on GitHub).

## Voice input

- I often dictate prompts with Hex, so expect misheard words: "Harder" or "herder" is herdr, "TWUI" is TUI, "hex" can be Hex (the dictation app) or `hc`. Read for intent, and ask when a misheard word changes what I'm asking for.
- `hex mcp` reads my meeting transcripts; use it when I refer to a meeting or call.

## Terminal

- The multiplexer is Herdr, not tmux. Never run tmux commands, never check `$TMUX`, and never suggest tmux keybindings.
- When I ask how to do something in Herdr, answer with my keys below (prefix is Ctrl+B). For anything not listed, check `herdr --help` or tell me to press `prefix+?`; never guess a key.
- When the work itself is one of these flows, run the command in the last column rather than redoing the flow by hand. "Ask first" means ask me before running it.

| Key | Does | You run instead |
| --- | --- | --- |
| `prefix+t` | Start a task (Linear link or id, branch or free text) in its own worktree workspace with an agent | `herdr-task start <ticket> --project <repo> --title "<title>"` (see Git) |
| `prefix+m` | GitHub PR popup (herdr-github): mine, waiting for my review, this repo's; merge, draft/ready, worktree | `gh search prs --author=@me --state=open` to list; ask first before merging or opening worktrees |
| `prefix+i` | Recap popup (herdr-recap): every agent, the ones waiting on me first, with what each got to | `herdr agent list` |
| `prefix+y` | Review the branch: Codex and a no-edit Claude reviewer in splits | `herdr-task review` (ask first: starts agents) |
| `prefix+u` | Ship: the task's agent reviews, pushes, opens the PR, babysits it | Nothing: you already do this when the task is done (see Pull Requests) |
| `prefix+o` | Pick from the task's links (ticket, PR, changed files, checks, failing checks, branch) | Print the link instead |
| `prefix+alt+t` | Prune task worktrees whose branch has merged | `herdr-task prune` (ask first) |
| `prefix+f` | Open or focus a project workspace | Ask first |
| `prefix+a` / `prefix+shift+a` | Next / previous agent | |
| `prefix+alt+1..9` | Focus agent 1 to 9 in the sidebar | |
| `prefix+shift+o` | Jump to the latest notification | |
| `prefix+;` | Last pane (task agent and reviewer) | |
| `prefix+(` / `prefix+)` | Previous / next workspace | |
| `prefix+g` / `prefix+w` | Search everything / workspace navigation (j/k workspaces, h/l and ctrl+j/k panes) | |
| `prefix+shift+g` / `prefix+alt+x` | New / remove worktree | Ask first |
| `prefix+[` / `prefix+e` | Copy mode / scrollback in the editor | |
| `prefix+?` | Show every binding | |
| Ctrl-click a link | http(s) opens in the browser; a Linear link focuses its task's workspace if open, else the browser; a file path opens in nvim at its line | |

- Inside Herdr (`HERDR_ENV=1`), use the `herdr` skill for pane and agent control. Without asking you may inspect (`herdr pane current --current`, `pane list`, `agent list`, `pane read`) and open one sibling pane with `herdr pane split --current --direction right --cwd "$PWD" --no-focus` for a long-running process I should see (dev server, watcher, log tail).
- Ticket and PR labels in the sidebar come back by themselves after a Herdr restart (`herdr-task retag` runs at startup); if one is missing, run `herdr-task retag` rather than reporting metadata by hand.
- Ask first before creating workspaces, tabs or worktrees outside `herdr-task start`, starting another agent, sending input to a pane you did not create, or closing anything. Herdr owns notifications: do not add bell, sound or notify hooks.
- This table is checked against `herdr/.config/herdr/config.toml` by `herdr/check-keymap`: change both together.
- In the Herdr desktop app (`HC_TERMINAL_ID` is set), you run in herdr-core, not the TUI: the `herdr` CLI, `herdr-task` and the table's "you run instead" commands do not apply there, except `herdr-task start` (it opens an app space there, see Git) and the child-session commands `herdr-task report`, `children`, `result` and `end-child` (see Git). Use `hc` (`hc --skill`) for terminals and agents, and `herdr-app --skill` for the window. Its keys are the same Ctrl+B keys (`herdr-app/keys.json`, checked by `herdr-app/check-keys`).

## Git

- Inside Herdr (`HERDR_WORKSPACE_ID` or `HC_TERMINAL_ID` is set) the pane's cwd is usually a task worktree that `herdr-task` created under `~/.herdr/worktrees`. Work there and never create another worktree for the same task.
- Otherwise create worktrees with the harness's native worktree tool (e.g. Claude Code's EnterWorktree / Agent `isolation: "worktree"`). Never run `git worktree add` manually, and never create sibling directories (`../<repo>-something`). If no native tool exists, use `<repo>/.claude/worktrees/<branch>` (gitignored).
- Asked to start or pick up a ticket while inside Herdr: in the desktop app, start it in its host (below). In the TUI, or when the ticket is its own host, run `herdr-task start <ticket link> --project <repo> --title "<title>"` (look the title up with the Linear MCP first). It creates the worktree workspace (in the desktop app, a space) and starts a fresh agent there with the ticket as its first prompt. Either way the work runs in that new session, and the current pane carries on with its own task.
- A task branch carries the ticket id (for example `abc-123-short-title`) so Linear links it. Put the id in the PR title or body too.
- A new ticket is a child of the ticket whose work it belongs to. Before creating one, look the parent up in Linear (the ticket in hand, its parent, or the existing ticket its siblings sit under), and set it with `parentId`. Ask only when two parents fit equally well.
- One pane, one branch, one PR. When the ticket also needs a change in another repository, start that change as its own session (a child of this one in the desktop app, `herdr-task start ... --prompt "<one-paragraph brief of the change needed there>"` in the TUI) and carry on here. Unrelated work in the same repository gets its own ticket, started in its host.
- Same work or separate work: a helper for this task (same branch and PR: a review, a lookup, a parallel slice) is a child terminal, `hc run --bg --name <name> ...`, which keeps its parent so it shows under this task. A one-shot helper runs headless and removes itself once you have its result: `hc run --bg --rm --name <name> claude -p "..."`. In Rex (`REX_BLOCK` set), start a helper with `herdr-task child <name> -- claude "..."` (a pane to the right that knows its parent); the child-session commands below then work the same there. Separate work (its own ticket, branch or PR) goes to its host. Every session keeps a parent or a space of its own: `hc run --no-parent` gives neither, so it never appears in the sidebar.
- A child session (an hc terminal with a parent) reports to its parent, not through its screen: `herdr-task report <groom|build|pr|ready|needs-you|done> "<result>"` at the end of each turn (a Stop hook asks for it). The result is a few lines: what you did, the PR, what is left, or the exact question (`needs-you`). A parent reads `herdr-task children` (phase and first result line of each) and `herdr-task result <name>`, never `hc read`, unless a child never reported.
- A parent ends its own child sessions when their work is done; nothing ends them for it. `herdr-task children` lists yours with `end:` on the ones that look finished (PR merged at its tip, or a helper idle a while); a Stop hook and a note from the app sidebar point them out. Judge each: end it with `herdr-task end-child <name>` (it also removes a merged, clean worktree), or keep it while you still need it (a follow-up, an answer you have not read).

### Host (desktop app)

A space is one parent ticket's tree: the parent ticket's agent, with each sub-ticket running as its child session on its own branch and PR. A ticket's **host** is the space it belongs in. Find it before starting the ticket:

1. Look up the ticket's parent in Linear. The host is the open space for that parent: `herdr-app ls` lists spaces, and a space's name starts with its ticket id. When the parent has no space yet, open one with `herdr-task start <parent ticket>`; that new space is the host.
2. A ticket with no parent: check the open spaces for one already on the same stream of work (`herdr-task streams --task <folder>=<name>`, one `--task` per space in `herdr-app ls`). The host is the one that clearly fits; ask when two fit equally. When none fits, the ticket is its own host: `herdr-task start <ticket>`.
3. In a host other than the ticket itself, run the ticket as a child of the host space's agent. A live child named after the ticket id, lowercased as hc names are (`dev-123`, see `hc ls`), already holds it: send it the request (`hc send dev-123 "..."`) rather than starting a second session on the same branch. Otherwise make its worktree with `herdr-task prepare <ticket> --project <repo> --agent none` (prints `path`), then `hc run --bg --parent <host agent's terminal> --name <lowercased ticket id> --cwd <path> claude "Work on <ticket link>: groom it, then implement it and open its PR."`. The host agent's terminal is the first terminal of the host space in `herdr-app ls`.

Done when the ticket runs either as a child in its parent's space or as a space of its own, and every sub-ticket of a parent sits in that parent's one space.

## Advisor

When an advisor model is configured (`advisorModel` in Claude settings), consult it at exactly these points and stay silent otherwise:

- Before locking a plan that touches more than one file: does it miss an invariant, a schema or an API contract?
- When the same test or compiler error fails twice: root cause, or a rabbit hole?
- Before declaring a task done or staging a commit: does the full diff hide a regression?

## AWS

When working with AWS, also read and follow
`~/dev/dotfiles/ai/agents/aws-agent-rules.md`.
