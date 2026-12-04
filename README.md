<p align="center">
  <img src="assets/banner.png" alt="claude-orchestrate: one advisor, two builders" width="100%">
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-3fb68b"></a>
  <img alt="Claude Code plugin" src="https://img.shields.io/badge/Claude%20Code-plugin-d97757">
  <img alt="Windows" src="https://img.shields.io/badge/platform-Windows-4c8df6">
  <img alt="Version" src="https://img.shields.io/badge/version-0.1.0-8a90a2">
</p>

<p align="center">
  <b>Claude plans and reviews. Antigravity and OpenCode build, in parallel, on their own quotas.</b>
</p>

---

Most multi-agent setups make the most expensive model do everything. **claude-orchestrate** flips that.
Claude becomes the *advisor*: it breaks the job down, writes tight briefs, checks the work and stitches it
together. The bulk of the token spend (reading code, writing boilerplate, tests, research, second-opinion
reviews) goes to two worker agents you already pay for:

| Role | Agent | Models | Good at |
|---|---|---|---|
| **Advisor** | Claude Code | your Claude model | architecture, interfaces, hard bugs, final review |
| **Worker** | Antigravity | Gemini (any tier your account has) | UI and frontend, web research, reading large codebases |
| **Worker** | OpenCode | **any model OpenCode can reach**: OpenCode Go and Zen (DeepSeek, GLM, Kimi, Qwen, MiniMax, Grok…), OpenAI, Anthropic, Google, OpenRouter, local models | backend logic, tests, refactors, bulk edits, code review |

No server, no SDK, no framework. Just a Claude Code plugin, a few PowerShell scripts and plain Markdown files.

## See it run

<p align="center"><img src="assets/demo.png" alt="Three tasks dispatched to two agents and collected in one run" width="100%"></p>

Three tasks, two agents, one `wait`. Each worker reports back in a ≤150-word header, so Claude never
reads a single line of worker logs.

## How it works

<p align="center"><img src="assets/flow.png" alt="Claude writes task briefs, workers write results and leave notes for each other" width="100%"></p>

1. **Plan.** Claude splits the goal into tasks whose files don't overlap and agrees the interfaces up front.
2. **Brief.** Each task becomes `.orch/tasks/<id>.md`: goal, `Scope:` (the only files it may touch), and a
   done-when check. A worker contract is appended automatically.
3. **Dispatch.** Tasks go to both workers at once, non-blocking. Claude takes the hardest piece itself meanwhile.
4. **Collect.** `wait` returns as soon as any worker finishes, with `STATUS / SUMMARY / FILES / VERIFY / NOTES`.
5. **Review.** Claude checks `git diff --stat` and the hunks that matter, or sends a big diff to the *other*
   worker for cross-review and reads only the verdict.
6. **Hand off.** `HANDOFF.md` keeps the state, so the next Claude session continues where this one stopped.

## Features

- **Parallel by default.** Both workers run at the same time; Claude keeps working instead of waiting.
- **Token-lean protocol.** Briefs point to paths instead of pasting code; results are capped headers.
- **Scope guard.** Dispatch refuses any task whose files overlap a worker that is still running, even one
  started by an earlier session.
- **Session handoff.** A SessionStart hook shows the handoff notes, running workers and unreviewed results.
  It prints nothing in projects that don't use the plugin.
- **Worker-to-worker notes.** Agents leave each other messages in an append-only `messages.md`.
- **Fallbacks built in.** OpenCode retries once on a fallback model; an unknown Antigravity model id drops
  back to the `pro`/`flash` tier.
- **Bring your own models.** Swap any model in one JSON file; nothing is hard-wired to a provider.

## Install

**Requirements:** Windows with PowerShell 5.1+, [Claude Code](https://claude.com/claude-code),
[Antigravity](https://antigravity.google) (opened and signed in once) and
[OpenCode](https://opencode.ai) (desktop app or CLI, with at least one provider connected).

In Claude Code:

```
/plugin marketplace add AhadIKK/claude-orchestrate
/plugin install orchestrate@claude-orchestrate
```

Then ask for it in plain words:

> *orchestrate this: add JWT auth to the API, with tests and a login page*

Add `.orch/` to your project's `.gitignore`, and commit before a run so every worker change is easy to review
and revert.

## Choose your models

Defaults live in `skills/orchestrate/config.json`. Override any key in `~/.claude/orchestrate.config.json`
(it survives plugin updates):

```json
{
  "oc_model":        "opencode-go/kimi-k3",
  "oc_model_cheap":  "opencode-go/qwen3.8-flash",
  "oc_fallback":     "opencode-go/glm-5.4",
  "agy_model":       "pro",
  "agy_model_cheap": "flash"
}
```

| Key | Meaning | Where to find values |
|---|---|---|
| `oc_model` / `oc_model_cheap` | OpenCode model for normal / light tasks | `opencode models` (any `provider/model`) |
| `oc_fallback` | retried once if the main model ends without a result | same list |
| `agy_model` / `agy_model_cheap` | Antigravity model for normal / light tasks | `flash_lite`, `flash`, `pro`, or a catalog id such as `gemini-4-hydrogen-tiered-high` |
| `oc_exe`, `agy_app`, `agy_ls` | install paths | only if yours differ; `opencode` on PATH is found automatically |

Claude picks the light model with `-Model cheap` for renames, formatting and summaries.

## What's in `.orch/`

| File | Written by | Purpose |
|---|---|---|
| `tasks/<id>.md` | Claude | the brief plus the worker contract |
| `results/<id>.md` | worker | the compact result header |
| `board.md` | Claude | who owns which files right now |
| `messages.md` | everyone | append-only notes between agents |
| `HANDOFF.md` | Claude | state for the next session |
| `logs/` | scripts | worker logs, read only when something fails |

## Good to know

- **Workers run with auto-approval.** They can edit files and run commands inside your project. The skill
  tells Claude never to brief them to push, deploy, handle secrets or spend money, but keep using git.
- **Antigravity is driven through its local `agentapi`.** It isn't a documented public API and may change
  with app updates. Conversations appear in Antigravity's Agent Manager as `orch-<task-id>`, without a
  workspace attached; they still work on your project through absolute paths.
- **Windows only for now.** The scripts are PowerShell. macOS and Linux support is the top roadmap item.

## Roadmap

- [ ] macOS and Linux (PowerShell 7 or POSIX shell scripts)
- [ ] Worktree isolation per worker
- [ ] More workers (Codex CLI, Gemini CLI, Aider)
- [ ] Token and time report per run

Issues and PRs are welcome.

## License

[MIT](LICENSE) © AhadIKK
