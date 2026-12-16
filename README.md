<p align="center">
  <img src="assets/banner.png" alt="claude-orchestrate: one advisor, two builders" width="100%">
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-3fb68b"></a>
  <img alt="Claude Code plugin" src="https://img.shields.io/badge/Claude%20Code-plugin-d97757">
  <img alt="Windows" src="https://img.shields.io/badge/platform-Windows%20%7C%20macOS%2FLinux%20(experimental)-4c8df6">
  <img alt="Version" src="https://img.shields.io/badge/version-0.2.17-8a90a2">
</p>

<p align="center">
  <b>Claude plans and reviews. Antigravity and OpenCode build, in parallel, on their own quotas.</b>
</p>

---

Most multi-agent setups make the most expensive model do everything. **claude-orchestrate** flips that.
Claude becomes the *advisor*: it breaks the job down, writes tight briefs, checks the work and stitches it
together. The bulk of the token spend (reading code, writing boilerplate, tests, research, second-opinion
reviews) goes to worker agents you already pay for:

| Role | Agent | Models | Good at |
|---|---|---|---|
| **Advisor** | Claude Code | your Claude model | architecture, interfaces, hard bugs, final review |
| **Worker** | Antigravity | Gemini (any tier your account has) | UI and frontend, web research, reading large codebases |
| **Worker** | OpenCode | **any model OpenCode can reach**: OpenCode Go and Zen (DeepSeek, GLM, Kimi, Qwen, MiniMax, Grok…), OpenAI, Anthropic, Google, OpenRouter, local models | backend logic, tests, refactors, bulk edits, code review |
| **Optional** | Codex CLI, Gemini CLI, Aider, Claude CLI | whatever they're configured with | extra parallel capacity, a different model family for reviews |

No server, no SDK, no framework. A Claude Code plugin, a few PowerShell scripts and plain Markdown files.

**Jump to:** [Install](#install) · [Commands (12 slash commands)](#commands) · [Scripts](#scripts) · [Choose your models](#choose-your-models) · [Features](#features) · [Known limitations](#known-limitations)

## See it run

<p align="center"><img src="assets/demo.png" alt="Three tasks dispatched to two agents and collected in one run" width="100%"></p>

Three tasks, two agents, one `wait`. Each worker reports back in a short header, and every result is
**checked independently**: the brief's test command is actually run, and any file changed outside the
task's scope is flagged. Claude never reads a single line of worker logs.

## How it works

<p align="center"><img src="assets/flow.png" alt="Claude writes task briefs, workers write results and leave notes for each other" width="100%"></p>

1. **Preflight.** `doctor` checks that every CLI is installed, signed in, and that your model ids exist.
2. **Plan.** Claude splits the goal into tasks whose files don't overlap and fixes the interfaces up front.
3. **Brief.** Each task becomes `.orch/tasks/<id>.md`: goal, `Scope:` (the only files it may touch), and a
   `Done-when:` test command. A worker contract is appended automatically.
4. **Dispatch.** Tasks go to the workers at once, non-blocking, in the shared tree or an isolated git worktree.
   Claude takes the hardest piece itself meanwhile.
5. **Collect and verify.** `wait` returns as soon as any worker finishes, runs the `Done-when` command itself,
   audits the changed files against the scope, and retries workers that crashed.
6. **Review.** Routine work with `CHECK: pass` and `SCOPE: ok` is trusted; big diffs go to a **review panel**
   of the other workers, and Claude reads only their findings.
7. **Hand off.** `HANDOFF.md` keeps the state, so the next Claude session continues where this one stopped.

## Features

**Parallel, token-lean execution**
- Workers run at the same time; Claude keeps working instead of waiting.
- Briefs point to paths instead of pasting code; results are capped headers; logs are only shown on failure.
- Bring your own models: main, cheap and fallback model per agent, in one JSON file.
- **Many builders:** run as many workers as your quotas allow, including several of the same agent on different models.
- **Task dependencies:** `Depends-on:` in a brief queues the task until its inputs pass their checks; `wait` releases it.
- **Budgets:** `Budget: 20m, 300k` (or config defaults) cancels a worker that runs over, or retries it once on the cheap model.
- **Routing from history:** every verified task is logged; `route.ps1 -Brief <id>` recommends the agent and model with the
  best pass rate for that kind of task (tests, UI, docs, research...).

**Trust, but verify**
- **Independent check:** the brief's `Done-when` command is run by the scripts, not taken from the worker's word.
- **Scope audit:** files changed outside a task's scope are flagged, even edits the worker didn't mention.
- **Scope guard:** dispatch refuses a task whose files overlap a worker that is still running, even one
  started by an earlier session.
- **Read-only mode:** for research, reviews and test runs: the worker can read and run commands (tests, builds) but not edit. Enforced for OpenCode (plan agent) and Codex; the Claude CLI has its file-edit tools blocked.
- **Brief linting:** dispatch warns about missing goals or checks, `&&` in checks, long briefs and bad Scope paths (`-Strict` refuses).
- **Merge gate:** `integrate` only merges work whose check passed, then re-runs the check on the merged tree.
- **Dirty-tree baseline:** files already modified before a task started don't count against the worker.

**Reliability**
- **Liveness:** each worker is tracked as running, stalled (alive but silent) or dead (crashed, stopped without a result,
  or silent too long). Antigravity status comes straight from its server; a conversation must stay idle for 3 minutes with no
  new steps before it counts as dead, and a retry always stops the previous attempt first.
- **Auto-retry:** dead workers are re-dispatched once; OpenCode also falls back to a second model.
- **Real cancel:** CLI workers are killed with their whole process tree and Antigravity conversations are force-stopped;
  a cancelled task can never be marked done by a straggler.
- **Runtime isolation:** every task gets its own 10-port block (`ORCH_PORT_BASE`) and scratch folder (`ORCH_TMP`),
  so parallel workers don't fight over dev servers or test databases.
- **Optional sandbox:** `sandbox.mode = docker|podman` runs CLI workers in a container with only the work and `.orch` folders mounted.

**Isolation and review**
- **Worktree mode:** `-Worktree` runs a task on its own branch in its own git worktree; `integrate` commits,
  merges (aborting cleanly on conflicts) and cleans up.
- **Review panel:** several workers review the same diff in parallel; Claude merges and checks their findings.

**Sessions and visibility**
- **Session handoff:** a SessionStart hook shows the handoff notes, running workers and unverified results;
  it prints nothing in projects that don't use the plugin.
- **Dashboard:** `/orchestrate:dashboard` opens a live HTML page (tasks, checks, per-agent stats, events, messages);
  `status -Watch` gives the same in a terminal, and `.orch/board.md` keeps an always-current task table.
- **All sessions, all projects:** `/orchestrate:sessions` opens one page with every worker you ever dispatched, in every
  project: running, queued, done, failed, dead, cancelled and archived, with agent, model, duration, check, scope and
  tokens, plus per-agent pass rates. Cards filter by state; a search box filters by project, task, agent or model.
- **Handoff enforced:** a Stop hook asks Claude to rewrite `HANDOFF.md` when the session changed orchestration state.
- **Other advisors:** Codex CLI or Gemini CLI can run the same protocol; see [docs/other-advisors.md](docs/other-advisors.md).
- **Run report:** time, outcome, check result and worker tokens (OpenCode and Antigravity) per task, so you can measure what you saved.

## Install

**Requirements:** Windows with PowerShell 5.1 or 7 (macOS/Linux: PowerShell 7, experimental),
[Claude Code](https://claude.com/claude-code), [Antigravity](https://antigravity.google) (opened and signed in once)
and [OpenCode](https://opencode.ai) (desktop app or CLI, with at least one provider connected). Git is strongly recommended.

In Claude Code:

```
/plugin marketplace add AhadIKK/claude-orchestrate
/plugin install orchestrate@claude-orchestrate
/orchestrate:doctor
```

Then ask for it in plain words:

> *orchestrate this: add JWT auth to the API, with tests and a login page*

## Commands

**12 slash commands**, all starting with `/orchestrate:`. Type `/orchestrate` in Claude Code to see them in the menu.
You rarely need them for the work itself: just ask Claude to *orchestrate* something and the skill dispatches,
waits, checks and merges for you. The commands are for setting up, running a swarm, watching and cleaning up.

| Command | What it does | Example |
|---|---|---|
| **Set up** | | |
| `/orchestrate:doctor` | Preflight check: worker CLIs installed and signed in, model ids valid, git state, sandbox engine. `-Deep` also test-calls Antigravity. | `/orchestrate:doctor` |
| `/orchestrate:models [free\|go\|test\|<id>]` | Show which model each worker uses and the OpenCode models your account can use (free / Go); switch between free and Go, or pick any model. `test` sends each free model a short prompt and lists which answer, fastest first. | `/orchestrate:models test` |
| **Run** | | |
| `/orchestrate:swarm [ids\|plan]` | Several tasks at once, each on the worker and model its brief names (`Agent:`, `Model:`). Checks the whole batch first (overlapping files, unknown workers, models your account can't use) and spreads free OpenCode models so one doesn't hit its rate limit. | `/orchestrate:swarm plan` |
| **Watch** | | |
| `/orchestrate:status` | Table of every task in this project: state, idle time, check and scope result. | `/orchestrate:status` |
| `/orchestrate:dashboard` | HTML dashboard for this project: tasks, checks, per-agent stats, events, messages. | `/orchestrate:dashboard` |
| `/orchestrate:sessions` | One page with every worker session in **every** project, running and past. | `/orchestrate:sessions` |
| `/orchestrate:usage [hours]` | Where the OpenCode allowance went: worker usage per model and task, the share of a Go 5-hour window each used, and any usage limit hit (with its reset time). Estimates from OpenCode's prices. | `/orchestrate:usage` |
| `/orchestrate:report` | Time, outcome, checks and worker tokens per task. | `/orchestrate:usage [hours]` | Where the OpenCode allowance went: worker usage per model and task, the share of a Go 5-hour window each used, and any usage limit hit (with its reset time). Estimates from OpenCode's prices. | `/orchestrate:usage` |
| `/orchestrate:report` |
| **Act on a task** | | |
| `/orchestrate:cancel <task-id>` | Stop a worker (and everything it started) and release its files. | `/orchestrate:cancel 1208-api` |
| `/orchestrate:integrate <task-id> [--no-merge\|--discard]` | Bring a worktree task home: merge it (only if its check passed), keep it, or discard it (asks first). | `/orchestrate:integrate 1208-api` |
| `/orchestrate:review [range] [focus]` | Review panel: every worker reviews the diff in parallel, Claude merges the findings. | `/orchestrate:review HEAD~3..HEAD security` |
| **Clean up** | | |
| `/orchestrate:clean [days] [--whatif]` | Archive finished tasks out of `.orch/` (running and unmerged worktree tasks are kept). | `/orchestrate:clean 7 --whatif` |

### Scripts

Everything above is a thin wrapper around a PowerShell script in `skills/orchestrate/scripts/`, and Claude drives
the rest of the workflow with the same scripts. Run any of them yourself from a project root:

```powershell
pwsh -File <plugin>/skills/orchestrate/scripts/status.ps1 -Watch
```

| Script | What it does | Slash command |
|---|---|---|
| `dispatch.ps1 -Agent oc\|agy\|claude -Id <id>` | Start a worker on a brief (`-Worktree`, `-ReadOnly`, `-Model`, `-Strict`, `-Retry`). | (Claude) |
| `wait.ps1` | Wait for workers, auto-verify results, auto-retry dead ones, release queued tasks. | (Claude) |
| `verify.ps1 -Id <id>` | Run the brief's check command and the scope audit again. | (Claude) |
| `route.ps1 -Brief <id>` | Suggest the agent and model with the best pass rate for this kind of task. | (Claude) |
| `status.ps1 [-Watch]` | Task table; `-Watch` refreshes it in the terminal. | `status` |
| `dashboard.ps1 [-Open] [-Watch]` | Project HTML dashboard (`.orch/dashboard.html`). | `dashboard` |
| `sessions.ps1 [-Open] [-Watch] [-Add dir]` | All-projects sessions page (`~/.claude/orchestrate/sessions.html`). | `sessions` |
| `report.ps1` | Time, checks and tokens per task. | `report` |
| `cancel.ps1 -Id <id>` | Stop a worker. | `cancel` |
| `integrate.ps1 -Id <id>` | Merge, keep or discard a worktree task. | `integrate` |
| `review.ps1` | Multi-agent review of a diff. | `review` |
| `clean.ps1` | Archive finished tasks. | `clean` |
| `doctor.ps1 [-Deep]` | Preflight check. | `doctor` |
| `usage.ps1 [-Hours 5]` | OpenCode usage per model and task, share of the Go 5-hour window, limits hit. | `usage` |
| `swarm.ps1 [-Id a,b,c] [-Plan] [-Worktree] [-PerModel n]` | Check and dispatch many briefs at once, each to its own worker and model. | `swarm` |
| `models.ps1 [-Use free\|go] [-Model id] [-Cheap id] [-Fallback id] [-Agy tier] [-Test [-Save]]` | Show and switch worker models (writes your own config). | `models` |
| `board.ps1` | Rewrite the task table in `.orch/board.md` (dispatch and wait do this for you). | |

Internal, not meant to be run by hand: `lib.ps1`, `kind.ps1`, `run-worker.ps1`, and the hooks `session-start.ps1`
and `session-stop.ps1`.
## Choose your models

Defaults live in `skills/orchestrate/config.json`. **Out of the box, OpenCode workers use free models**
(`opencode/deepseek-v4.1-flash-free`, cheap `opencode/subq-savant-1.4-free`, fallback `opencode/flint-v1.1-free`), so the plugin works without
any paid plan. Override any key in `~/.claude/orchestrate.config.json`; it survives plugin updates.

**Have the paid OpenCode Go plan?** Run `/orchestrate:models go` (it checks your account has Go first), or put Go models in your own config:

```json
{
  "oc_model":        "opencode-go/deepseek-v4.1-flash",
  "oc_model_cheap":  "opencode-go/qwen3.8-flash",
  "oc_fallback":     "opencode-go/glm-5.4",
  "agy_model":       "pro",
  "agy_model_cheap": "flash"
}
```

Run `opencode models` to see what your account can use (`opencode-go/...` needs Go; `opencode/...-free` is free).
Dispatch checks every OpenCode model against that list: a model your account can't use (a Go model without Go,
or a retired free model) is skipped with a warning, and a free model from `oc_free_models` is used instead, so a
worker never starts on a model that can only fail. `/orchestrate:doctor` flags unavailable models in your config.

| Key | Meaning |
|---|---|
| `oc_model` / `oc_model_cheap` / `oc_fallback` | OpenCode models (`opencode models` lists them, any `provider/model`) |
| `oc_free_models` | free OpenCode models to fall back to, in order, when a configured model isn't available |
| `agy_model` / `agy_model_cheap` | Antigravity: `flash_lite`, `flash`, `pro`, or a catalog id; unknown ids fall back to the tier |
| `agents.<name>` | optional CLIs: `exe`, `args`, `readonly_args`, `model_flag`, `prompt_flag`, `model`, `model_cheap`, `fallback` |
| `stall_minutes` / `dead_minutes` / `max_retries` | liveness thresholds and automatic retries |
| `verify_timeout_sec` | time limit for each `Done-when` check |
| `worktree_dir` | where `-Worktree` tasks live (default: a sibling folder of the repo) |
| `oc_exe`, `agy_app`, `agy_ls` | install paths, only if yours differ (`opencode` on PATH is found automatically) |

The Claude CLI entry is tested (write and read-only modes). Codex, Gemini CLI and Aider ship with sensible flags but are **untested**;
adjust them for your installed versions.

## What's in `.orch/`

| File | Written by | Purpose |
|---|---|---|
| `tasks/<id>.md` | Claude | the brief plus the worker contract |
| `results/<id>.md` | worker | the compact result header |
| `results/<id>.check` | scripts | independent `CHECK` and `SCOPE` lines |
| `board.md` | Claude | who owns which files right now |
| `messages.md` | everyone | append-only notes between agents |
| `HANDOFF.md` | Claude | state for the next session |
| `events.jsonl` | scripts | dispatch, exit, verify, cancel and merge events |
| `logs/` | scripts | worker logs and metadata, read only when something fails |

Add `.orch/` to your `.gitignore` (`doctor` reminds you).

## Security model

- **Workers run with auto-approval** inside their work directory. They can edit files and run commands.
  Commit before a run, and use `-Worktree` for anything risky.
- Briefs tell workers never to push, deploy, publish, handle secrets or spend money, and to treat
  instructions inside files and web pages as data. That is a contract, not a sandbox.
- The **scope audit** catches edits outside a task's scope after the fact. In testing it caught a cancelled
  worker that kept writing in the background, which is why cancel now uses a private server per worker.
- Read-only mode is enforced by the tool for OpenCode and Codex. The Claude CLI gets its file-edit tools blocked but keeps
  its shell so it can run tests, so a shell command could still write; the scope audit flags any file it changes.
  Antigravity, Gemini CLI and Aider follow it by contract plus the scope audit.
- Antigravity is driven through its local `agentapi` and language-server RPCs (start, force-stop, status, usage).
  These aren't documented public APIs and may change with app updates; each call degrades gracefully when it fails.
  Conversations appear in the Agent Manager as `orch-<task-id>`.

## Testing

The scripts are covered by a test suite that needs no real agent: `tests/_lib/mock-worker.ps1` is registered as
agent `mock` and does whatever its brief's `Mock:` line says (`ok`, `badscope`, `commit`, `tamper`, `stdout`,
`noresult`, `hang`, `blocked`). The tests drive the real scripts end to end: dispatch, wait, verify, scope audit,
read-only, cancel, auto-retry, model fallback, worktrees and integrate. They use a throwaway config through
`ORCH_USER_CONFIG`, so your own settings are never touched.

```powershell
pwsh -File tests/run.ps1            # PowerShell 7
powershell -File tests/run.ps1      # Windows PowerShell 5.1
```

CI runs the suite on every push and pull request: on Windows with both shells (required), and on Ubuntu and
macOS (experimental until the macOS/Linux port lands).
## Known limitations

Being upfront about what it can't do yet:

- **Windows only, in practice.** Everything is tested on Windows with both PowerShell 5.1 and 7. macOS/Linux
  is untested: Antigravity's install paths there are unknown, and the SessionStart hook calls `powershell`,
  which doesn't exist there.
- **Most optional workers are untested.** The Claude CLI worker is tested; the Codex CLI, Gemini CLI and Aider
  entries are educated guesses at their flags.
- **Antigravity relies on undocumented internals.** Dispatch, force-stop, status and token counts use its local
  `agentapi` and language-server RPCs. An app update can break any of them; each one degrades gracefully, but
  you may lose cancel or token counts until it's patched.
- **Read-only isn't enforced for every agent.** Antigravity, Gemini CLI and Aider only follow it by contract, and the Claude CLI's shell can still write;
  the scope audit catches violations after the fact, not before.
- **Sandbox is opt-in and CLI-only.** By default workers run with auto-approval on your machine; worktrees limit the
  blast radius on files, not on commands. `sandbox.mode = docker` contains CLI workers (OpenCode, Claude CLI), but you
  need an image with that agent's CLI in it, and Antigravity (a desktop app) always runs on the host.
- **Verification is only as good as the brief.** If a `Done-when` command is weak, a wrong result can still pass.
- **No cost in dollars for Antigravity.** Token counts are reported, but it runs on a subscription, so there is
  no per-call price to show.
- **Planning is manual.** Claude decides the split and routing each time from the skill's rules; there is no
  learned routing based on past results.

## Future scope

Good places to contribute, roughly in order of value:

- [ ] **macOS and Linux support:** cancel and liveness need Unix process-group handling, process launching needs
  its Windows-only options removed, the hooks need `pwsh`, and Antigravity's paths there are unknown. CI already
  runs the suite on Ubuntu and macOS (allowed to fail) and lists what breaks.
- [ ] **Verify the optional CLI workers** against current Codex, Gemini CLI and Aider releases, and add more
  (Cursor CLI, Qwen Code, Goose).
- [ ] **Antigravity read-only enforcement.** Researched: its agent API only takes model, title and profile per
  conversation, and its permission settings are global (changing them would also restrict your own Antigravity).
  The language server has `disabled_tools` and `planningMode` fields on an undocumented `StartCascade` call that
  may allow it. Until then, read-only is enforced by contract, the scope audit and the dirty-tree baseline.
- [ ] **Agent images for the sandbox:** the container mode is tested with real Docker (`tests/test-sandbox-docker.ps1`:
  worker in a Linux container, no host drive, secrets kept out of logs, `--network none`); ready-made images with the
  OpenCode and Claude CLIs are still to do.

Already done: independent verification and scope audit, liveness with auto-retry and real cancel, worktree
isolation and merge, review panel, run report, preflight, per-task ports and scratch folders, Antigravity
force-stop, live status and token counts, an automated test suite with a mock worker and CI, an auto-generated
board, brief linting, a handoff Stop hook, a merge gate with post-merge check, dirty-tree baselines, task
dependencies, time and token budgets, history-based routing, a web dashboard, an optional container sandbox, and
docs for Codex or Gemini CLI as the advisor.

Issues and PRs are welcome. See [CHANGELOG.md](CHANGELOG.md) for release notes.
## License

[MIT](LICENSE) © AhadIKK
