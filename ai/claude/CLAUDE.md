@~/dev/dotfiles/ai/agents/AGENTS.md

## Model routing

Main session only; a subagent ignores this section, does its own task and reports. This is automatic: it applies without `/delegate`.

The main session keeps the decisions: diagnosis, the exact change, reading diffs, the one full test run, commit, Codex review, push, PR text. Delegate when it pays (output that would flood your context, independent pieces worth running in parallel, a large decided change), and then to the cheapest row below. The jev-model-router mod sets each spawn's model from its agent type, so leave `model` unset unless a row says otherwise.

| Work | Agent | Model |
| --- | --- | --- |
| Repo search: where or how X works, call sites, config, tests, checking a claim against code | `Explore` | haiku; pass `model: sonnet` when the answer needs design judgment |
| CI and Buildkite logs, Datadog, gh comment dumps, Linear lists, any large CLI or API output | `fetcher` | haiku |
| Docs, changelogs, GitHub issues, plugin or example repos, comparing tools | `researcher` | sonnet |
| Anything in Chrome. The main session never drives Chrome | `browser` | sonnet |
| Well-specified edit, rename, boilerplate, an already-diagnosed fix | `mechanical-editor` | haiku |
| Feature, bug fix or refactor whose approach is decided, spelled out file by file | `feature-implementer` | sonnet |
| Delegated work that fits no row | `general-purpose` | Jev picks haiku or sonnet |
| Waiting on CI, a deploy, a merge or a metric | background Bash watcher printing one line when it flips | no agent |

- Work directly when the delegation would cost more than the work: a known file or command, a few targeted searches, or an edit in files already read.
- Opus for a subagent only when the task needs it: start the description with `[opus]`.
- A brief states the exact question or change, the answer shape with a length cap, and a stop condition. Long diagnosis goes in the task list, not the brief.
- One agent per question, one implementer per file (group every change a file needs into one dispatch). Never re-dispatch a failed or empty agent: do that lookup yourself.
- Verify delegated edits by reading the diff and running the tests yourself, never by the agent's report. Implementers run only the specs they touched; run the full suite once before committing.

### Non-Claude models (headless)

The Agent tool only accepts haiku/sonnet/opus/fable. The LiteLLM gateway's other models run headless via Bash `claude -p --model <gateway-id>`, read-only, with the output read back before it is relied on. Route by work:

| Work | Model |
| --- | --- |
| Bulk read-only sweeps: log and metric queries, kubectl dumps, repo sweeps, large CLI output | `deepseek/deepseek-flash` |
| Same, second choice when deepseek is slow or down | `glm-5p3-flash` |
| Cross-checking a decision, a diff or a claim from a different vendor family | `gpt-5.4-mini` |
| Avoid | `gemini-3.5-flash-lite` (LiteLLM error, 2026-10-28); `kimi-k3` until a tool-loop test passes (Kimi K2 drops tool calls silently in LiteLLM, issue #34522) |

A headless run is one question with a bounded answer, the same discipline as a subagent brief. Test a model with a short kubectl/grep loop before first use in a session; none of these have published tool-use benchmarks.

## Memory

Do not save project-status snapshots as memories (open TODOs, review rounds, handoffs, dated research, "current state of X"): git, PRs, and Linear are the record for those. Save only durable constraints, gotchas, preferences, and reference facts.

<!-- CODEGRAPH_START -->
## CodeGraph

CodeGraph builds a semantic knowledge graph of codebases for faster, smarter code exploration.

### If `.codegraph/` exists in the project

`codegraph_explore` and `codegraph_context` return large amounts of source code, so for broad exploration ("how does X work?", "explain the Y system") prefer an Explore agent over calling them in the main session.

**When spawning Explore agents**, include this instruction in the prompt:

> This project has CodeGraph initialized (.codegraph/ exists). Use `codegraph_explore` as your PRIMARY tool — it returns full source code sections from all relevant files in one call.
>
> **Rules:**
> 1. Follow the explore call budget in the `codegraph_explore` tool description — it scales automatically based on project size.
> 2. Do NOT re-read files that codegraph_explore already returned source code for. The source sections are complete and authoritative.
> 3. Only fall back to grep/glob/read for files listed under "Additional relevant files" if you need more detail, or if codegraph returned no results.

**The main session may only use these lightweight tools directly** (for targeted lookups before making edits, not for exploration):

| Tool | Use For |
|------|---------|
| `codegraph_search` | Find symbols by name |
| `codegraph_callers` / `codegraph_callees` | Trace call flow |
| `codegraph_impact` | Check what's affected before editing |
| `codegraph_node` | Get a single symbol's details |

### If `.codegraph/` does NOT exist

At the start of a session, ask the user if they'd like to initialize CodeGraph:

"I notice this project doesn't have CodeGraph initialized. Would you like me to run `codegraph init -i` to build a code knowledge graph?"
<!-- CODEGRAPH_END -->

@RTK.md
