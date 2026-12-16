# Changelog

## 0.2.17 (2026-12-17)

### Fixed
- **A run could use a whole OpenCode Go 5-hour window in minutes.** When the main model ended without a result, the worker
  switched to the fallback, and the Go preset's fallback was `glm-5.4`, which uses about 16x the Go allowance per step of
  `deepseek-v4.1-flash` (a 5-hour window holds ~80 of its steps). Now:
  - a model that stops cleanly without a result is not retried on another model; the task ends blocked with the model's reason
  - a usage-limit error (Go 5-hour/weekly/monthly, free-model limit, HTTP 429) is recorded with its reset time; every Go model
    is skipped until then (they share one allowance), the task ends blocked rather than dead (no retry), and new dispatches
    move to a free model
  - a Go fallback that costs more than 3x the main model per step is dropped, a free task never falls back to a paid model,
    and a Go task gets a free last resort (`oc_go_last_resort`, `opencode/deepseek-v4.1-flash-free`)
  - the Go preset (`/orchestrate:models go`) is deepseek, then `hy4-flash` (the cheapest Go model) for cheap and fallback
- Read-only OpenCode workers (plan mode) refused briefs that asked for files; the contract now tells them to report in their
  final message, and lint warns about a read-only brief with a Done-when check.

### Added
- **`/orchestrate:usage`** (`usage.ps1`): worker usage per model and task over the last hours, the share of a Go 5-hour window
  each used, all OpenCode use today (`opencode stats`), and any active usage limit.
- `/orchestrate:models` lists Go models cheapest first (steps per 5-hour window, peak-hour multipliers), from OpenCode's public
  price list, refreshed daily, so the order follows OpenCode's changes. Dispatch prints the Go window share used so far.
## 0.2.16 (2026-12-16)

### Added
- **Swarms: `/orchestrate:swarm`** (`swarm.ps1`): dispatch several briefs at once, each on its own worker and model. A brief's
  new `Agent:` and `Model:` lines say who does it and on which model (no line: `route.ps1`'s pick, else by `Kind:`).
  The whole batch is checked before anything starts: overlapping scopes (allowed when one task Depends-on the other),
  unknown workers, OpenCode models the account can't use, missing or circular Depends-on. `-Plan` prints the plan only.
- OpenCode tasks on free models without a `Model:` line are spread over `oc_free_models` (at most `swarm_per_model`,
  default 2, per model), so one free model doesn't hit its per-account rate limit.
- `dispatch.ps1 -Id <id>` alone uses the brief's `Agent:`/`Model:`; `-Agent`/`-Model` still win (retries keep the
  model they ran on, budget downgrades still go cheap).
## 0.2.15 (2026-12-15)

### Added
- **`/orchestrate:models test`** (`models.ps1 -Test`): sends every free OpenCode model (or `-Only` ids) a one-word prompt,
  4 at a time, and lists which ones answer, fastest first, and why the others failed. `-Save` writes the working ones as
  `oc_free_models`, the order dispatch falls back through.

### Changed
- Free defaults from that test (two runs agreed): cheap `opencode/subq-savant-1.4-free` and fallback
  `opencode/flint-v1.1-free` instead of `hy4-flash-free`, one of the slowest. `oc_free_models` lists the 9 working free models;
  `tidepool-alpha-free` is out (`Model is unavailable`).

## 0.2.14 (2026-12-14)

### Fixed
- **Older OpenCode versions work again.** OpenCode from npm (1.19.x) has no `run --standalone` and printed its help and quit,
  so every OpenCode worker failed. Dispatch now reads `opencode run --help` (cached per OpenCode install) and leaves out the
  options that version lacks (`--standalone`, `--auto`, `--format`, `--agent`), with a warning saying what that costs.
  `doctor` reports a missing option and suggests updating OpenCode. No `ocx` workaround is needed any more.
- **`opencode models` really can't hang the caller now.** On Windows, `Start-Process` with output redirection let the
  background OpenCode server inherit the caller's output pipe (the 0.2.13 fix still did). It now runs through `cmd` without
  handle inheritance, and a regression test checks that a leftover process can't hold the output open.

## 0.2.13 (2026-12-14)

### Fixed
- `opencode models` (dispatch's model check, `doctor`, `/orchestrate:models`) now runs with its output in a temp file and a
  45-second limit. Run through a pipe, the background OpenCode server it can start inherited the pipe and never exited,
  so the caller's output never closed and the command looked hung.

## 0.2.12 (2026-12-14)

### Added
- **`/orchestrate:models`** (`models.ps1`): shows which model each worker uses (and whether it comes from your config or
  the plugin), and lists the OpenCode models your account can use, split into free, other OpenCode Zen, Go plan and other
  providers. `free` / `go` switch OpenCode between the free defaults and the Go plan models (`oc_go_models`), refusing
  Go without Go access; `-Model` / `-Cheap` / `-Fallback` / `-Agy` set single models, checked against your account.
  Writes only your own config and keeps every other key in it.

## 0.2.11 (2026-12-14)

### Fixed
- **OpenCode workers no longer start on models the account can't use.** Out of the box OpenCode now uses free models
  (`opencode/deepseek-v4.1-flash-free`, cheap and fallback `opencode/hy4-flash-free`) instead of OpenCode's own default.
  Dispatch checks every OpenCode model against `opencode models` (cached for an hour): an unavailable one (a paid
  `opencode-go/*` model without the Go plan, a retired free model, an id Claude picked from an example) is skipped with
  a warning, and a free model from the new `oc_free_models` list is used instead. Users with the Go plan switch to Go
  models in `~/.claude/orchestrate.config.json` (README shows how); their setup is unchanged.
- The routing guide tells Claude to omit `-Model` or use `-Model cheap`, and never to copy model ids from docs.
- `doctor` explains that `opencode-go/*` models need the Go plan.

## 0.2.10 (2026-12-08)

### Added
- **README: every command in one place.** The Commands section lists all 9 slash commands grouped by job (set up, watch,
  act on a task, clean up) with an example each, plus a table of every script with its options; quick links at the top.
- **Sessions page:** `sessions.ps1` and `/orchestrate:sessions` write `~/.claude/orchestrate/sessions.html`, one page with every
  worker session in every project (running, queued, done, failed, dead, cancelled, and archived ones from the history),
  with agent, model, start, duration, check, scope and tokens, per-agent pass rates, state filters and search. Projects
  register themselves on dispatch (`~/.claude/orchestrate/projects.txt`, env `ORCH_PROJECTS`); `-Add <dir>` adds an
  older one. History lines now record the project `root`.

### Fixed
- Tests that don't use the shared harness could write into the real history when run on their own; they now use temp
  files too.

## 0.2.9 (2026-12-07)

### Added
- `tests/test-sandbox-docker.ps1`: the sandbox with a real container engine. The mock worker runs inside
  `mcr.microsoft.com/powershell` through dispatch, wait and verify; probes check that the host drive is not visible,
  `-e NAME` passes secrets without logging them, and `--network none` is offline. Skips when Docker is missing or runs
  Windows containers.

## 0.2.8 (2026-12-07)

### Fixed
- **Reused process ids:** Windows reuses pids quickly, so a finished worker's pid could belong to an unrelated new
  process. Status, clean, cancel and retry then treated a finished task as still running, and cancel or retry could
  kill the wrong process. Dispatch now records the worker's start time (`pid_start` in the meta), and a pid only
  counts as the worker if the start times match.

### Changed
- Tests set `ORCH_NO_BOARD=1` to skip the `.orch/board.md` refresh after every dispatch, wait, cancel and integrate
  (the board tests turn it back on). The suite runs about twice as fast: test-lint 138s → 48s, test-lifecycle 148s → 71s.

## 0.2.7 (2026-12-07)

### Added
- **Task dependencies:** `Depends-on: a, b` in a brief queues the task (`QUEUED`) until its inputs pass their checks;
  `wait` releases it automatically, marks it blocked if an input fails, and refuses cycles.
- **Budgets:** `Budget: 20m, 300k` in a brief, or `budget_minutes`/`budget_tokens` in config. `wait` cancels a worker
  that runs over, or with `budget_action: downgrade` retries it once on the cheap model.
- **Routing from history:** every verification is logged to `~/.claude/orchestrate/history.jsonl` (agent, model,
  task kind, check, time). `route.ps1 -Brief <id>` recommends the agent and model with the best pass rate for that
  kind of task. A `Kind:` line in a brief sets the kind; otherwise it is inferred from the Scope.
- **Web dashboard:** `/orchestrate:dashboard` (`dashboard.ps1 -Open -Watch`) writes a self-contained, auto-refreshing
  `.orch/dashboard.html`: counters, tasks with checks, per-agent stats, recent events and messages.
- **Optional sandbox:** `sandbox.mode` `docker` or `podman` (or `ORCH_SANDBOX`) runs CLI workers in a container with
  only the work and `.orch` folders mounted. Tested with a stand-in engine; needs images that contain each agent CLI.
- **Other advisors:** `docs/other-advisors.md` plus `templates/AGENTS.md` (Codex CLI) and `templates/GEMINI.md`
  (Gemini CLI) to run the same protocol with another advisor.

### Fixed
- **Antigravity workers were declared dead while still working.** Antigravity reports IDLE for a moment between
  steps; one such reading after the first minute counted as death, so `wait` started a *second* conversation on the
  same files. A conversation now has to stay idle for 3 minutes with no new steps (`agy_idle_dead_minutes`), and
  every retry stops the previous attempt first.
- A retry or post-merge check could abort on Windows PowerShell 5.1 when `taskkill` reported an already-exited child.
- Tests no longer write into the real routing history.

### Researched
- Antigravity read-only enforcement: not possible through its agent API today (see README "Future scope").
## 0.2.6 (2026-12-07)

### Added
- **Auto-generated board:** `board.ps1` rewrites the task table in `.orch/board.md` (between markers, your notes
  stay) on every dispatch, wait, cancel and integrate, so workers always see who owns which files.
- **Brief linter:** `dispatch` warns about a missing Goal or Done-when, several backticked spans, `&&`/`||` in the
  check (breaks Windows PowerShell 5.1), briefs over 25 lines, and Scope paths that are absolute, use `..` or point
  into `.orch/`. `-Strict` refuses such briefs.
- **Handoff Stop hook:** if this session changed orchestration state after `HANDOFF.md` was last written, Claude
  is asked to rewrite it before stopping. Silent in worker sessions, in projects without `.orch/`, and on the
  second stop.
- **`/orchestrate:clean`** (`clean.ps1`): archives finished tasks into `.orch/archive/`; running tasks and
  unintegrated worktrees are kept. **`/orchestrate:integrate`** as a command, confirming before `--discard`.
- **Integrate gate:** `integrate` only takes work whose check passed (`-Force` to override), and re-runs the check
  in the main tree after the merge (`POST-MERGE CHECK`).
- **Dirty-tree baseline:** files already modified when a shared-tree task starts no longer count against the
  worker unless it actually changes them.
- **Review panel picks installed agents** automatically (`REVIEWERS: ...`); `-Agents` still overrides.
- 7 new behaviour evals (fix loop, dead worker, scope conflict, prompt injection, resume, worktree, Stop hook).

### Changed
- `wait` shows only messages it hasn't shown before (at most 10).
- `/orchestrate:review` gives the full `wait.ps1` path.
## 0.2.5 (2026-12-06)

### Added
- **Mock worker** (`tests/_lib/mock-worker.ps1`): a fake CLI agent driven by a `Mock:` line in the brief
  (`ok`, `badscope`, `commit`, `tamper`, `stdout`, `noresult`, `hang`, `blocked`; `--model bad` fails so fallbacks
  can be tested), plus a shared test harness (`tests/_lib/harness.ps1`).
- **End-to-end tests:** `test-flow.ps1` (check pass/fail, scope violations, result recovery from stdout, read-only,
  tampered brief, scope guard, blocked) and `test-lifecycle.ps1` (cancel with kill-tree, model fallback, dead-worker
  retry, worktree integrate, worker commits, integrate refusal and discard, failing commit hook).
- **Test runner** `tests/run.ps1` and **GitHub Actions CI** (`.github/workflows/test.yml`): Windows with PowerShell 7
  and 5.1 (required), Ubuntu and macOS (experimental).

### Fixed
- **Claude CLI workers couldn't run any command in write mode** (`acceptEdits` refuses the shell in `-p` mode), so
  they could never run their own `Done-when` check. They now get `--allowedTools Bash,PowerShell`.
- **Parallel dispatches could still share a port** when a task record was being rewritten at the same moment.
  Reservations now live in `.orch/logs/ports.lock` itself, read and written only under the lock; task records
  are written atomically.
- **Parallel first dispatches in a new project** could fail creating `board.md`/`messages.md`.
- **Retrying a dead worker failed on Windows PowerShell 5.1** when the brief had no check command (5.1 stored
  "no command" as `{}`).
- Worker logs are UTF-8 on Windows PowerShell 5.1 too (they were mixed UTF-16/UTF-8).
## 0.2.4 (2026-12-06)

### Fixed
- **Parallel dispatches can't share ports:** the port block is reserved under an exclusive lock
  (`.orch/logs/ports.lock`) and published as a stub record before the worker starts. If dispatch fails, the
  stub is rolled back, so it never looks like a running task.
- **Half-written results don't count as finished:** a result needs both `STATUS:` and `SUMMARY:`; `wait`
  re-verifies when a result file is newer than its check.
- **Scope audit:** exact non-ASCII paths (`core.quotepath=false`, `-z`), a git error reports `SCOPE: unknown`
  instead of `SCOPE: ok`, and for worktree tasks files the worker *committed* are audited too (`base_sha`).
  Projects without git still fall back to a file scan.
- `verify` no longer runs the check in the main tree when a task's worktree is gone; it reports it.
- A re-dispatch deletes stale per-task files (Antigravity state, token cache, old verify scripts).
- `cancel` on a task that already finished keeps its result and only stops leftover processes.

### Changed
- Read-only workers may run commands (tests, builds, linters); the Claude CLI keeps its shell in read-only mode.
- The worker contract now forbids commits: the advisor commits (`integrate.ps1` for worktrees).
- `ORCH_USER_CONFIG` overrides the user config path (used by the tests).

### Added
- Test suite in `tests/` (dispatch ports, lib, verify, wait), each runs on PowerShell 5.1 and 7 with no real agents:
  `Get-ChildItem tests/*.ps1 | % { pwsh -NoProfile -File $_ }`.
## 0.2.3 (2026-12-06)

### Fixed
- **Check and scope can't be changed by the worker:** `dispatch` snapshots the brief's `Scope` and `Done-when`
  command into the task record; `verify`, the scope guard and the audit use that snapshot, not the brief, which
  the worker can edit. `dispatch` prints `check=<command>` and warns when the backticked text is not a command
  (e.g. an output format), which used to show up as a false `CHECK: FAIL`.
- **`integrate` can no longer lose work:** it refuses while the worker is still running (`-Force` to override),
  stops and keeps the worktree and branch when staging, committing (hooks, signing) or the merge fails, never
  removes a worktree with uncommitted changes, and reports non-conflict merge failures with git's real error
  instead of an empty `CONFLICT`.
- **`wait` shows the full NOTES block** (up to 20 lines, with a pointer to the rest) instead of only the
  `NOTES:` line, so the advisor doesn't need to open result files.
- **Claude CLI read-only mode** blocks the file-edit tools and MCP servers instead of using plan mode, which couldn't
  write a result and left plan files in `~/.claude/plans`. It keeps its shell, so read-only tasks can run tests and
  builds; the result is recovered from its output and the scope audit flags any file a command changes.
- **Claude CLI in a worktree** couldn't read its own brief (`.orch` is outside the worktree); `dispatch` now passes
  `--add-dir` (new per-agent `add_dir_flag` in config.json).

### Added
- `tests/test-wait-notes.ps1`, the first automated test (runs on PowerShell 5.1 and 7).
- The read-only contract now says commands (tests, builds, linters) are allowed, only file changes are not.
- `base_sha` recorded per task at dispatch, groundwork for auditing committed changes.
## 0.2.2 (2026-12-05)

### Fixed
- **Windows PowerShell 5.1:** git's "LF will be replaced by CRLF" warning made `integrate.ps1` fail whenever a
  worker wrote files with Unix line endings. All git calls now go through one wrapper that keeps stderr out of
  the error stream.
- `review.ps1` now shows git's real error for a bad range instead of "Nothing to review".
- CLIs installed in per-user folders that aren't on PATH (`~/.local/bin`, `%APPDATA%/npm`, `~/.bun/bin`…) are
  found by `dispatch` and `doctor`; the official Claude CLI installer puts it in `~/.local/bin`.

### Tested
- The full flow on **PowerShell 7.7** (Windows): doctor, dispatch to OpenCode and Antigravity, worktree,
  cancel, wait with verification, integrate, review panel, report and session start.
- The **Claude CLI worker**, in write and read-only modes.

## 0.2.1 (2026-12-05)

### Added
- **Antigravity force-stop**: `cancel.ps1` now stops Antigravity conversations for real (`ForceStopCascadeTree`), with the stop message as fallback.
- **Antigravity token counts** in `report.ps1` (from conversation metadata, cached per task).
- **Antigravity live status**: a conversation that stops without writing a result is marked dead within a minute instead of after `dead_minutes`; stalls are measured by step progress.
- **Runtime isolation**: each task gets a unique 10-port block (`ORCH_PORT_BASE`) and a scratch folder (`ORCH_TMP`), in the contract and the environment; `verify` runs checks with the same environment.
- Plugin icon, marketplace description and declared network hosts; `claude plugin validate` passes with no warnings.

### Fixed
- `report.ps1` measured dead tasks up to "now" instead of their last activity.

## 0.2.0 (2026-12-04)

### Added
- **Independent verification**: `wait` runs each brief's `Done-when` command itself (`verify.ps1`), with a timeout.
- **Scope audit**: files changed outside a task's scope are flagged (`SCOPE:` line), including undeclared edits.
- **Liveness tracking**: running / stalled / dead states from log activity and Antigravity conversation writes.
- **Auto-retry** of dead workers (`max_retries`), plus OpenCode model fallback.
- **`cancel.ps1`**: kills CLI workers with their process tree; asks Antigravity conversations to stop; a cancel marker
  prevents a straggling worker from turning a cancelled task into "done".
- **Worktree mode** (`-Worktree`) and **`integrate.ps1`** (commit, merge with conflict abort, cleanup, or discard).
- **Read-only mode** (`-ReadOnly`), enforced for OpenCode (plan agent), Codex and Claude CLI; results are recovered
  from the worker's output when it cannot write files.
- **Review panel** (`review.ps1`): several workers review one diff in parallel.
- **`doctor.ps1`** preflight, **`status.ps1 -Watch`** dashboard, **`report.ps1`** with per-task time, checks and
  OpenCode token/cost totals, and an `events.jsonl` run log.
- **Pluggable CLI workers**: Codex CLI, Gemini CLI, Aider and Claude CLI via `agents` in config (untested).
- **Slash commands**: `/orchestrate:doctor`, `:status`, `:review`, `:cancel`, `:report`.
- Skill split into a lean `SKILL.md` plus `references/` (routing, briefs, troubleshooting) and `evals/`.

### Changed
- Model defaults are now provider-neutral (empty = agent default); personal choices go in
  `~/.claude/orchestrate.config.json`, which also merges per-agent settings.
- OpenCode runs with `--standalone --format json`, so cancel really stops it and token usage is recorded.
- Scripts use forward-slash paths and the current PowerShell host, ready for PowerShell 7 on macOS/Linux (experimental).
- Worker contract adds a prompt-injection rule and a no-secrets rule.

## 0.1.0 (2026-12-04)
- First release: parallel dispatch to Antigravity and OpenCode, file-based briefs and results, scope guard,
  SessionStart handoff hook, model fallbacks.
