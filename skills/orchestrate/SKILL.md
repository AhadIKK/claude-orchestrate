---
name: orchestrate
description: Act as advisor/supervisor (Claude) over two worker agents, Antigravity (Gemini) and OpenCode (e.g. OpenCode Go models), running them in parallel on a coding or research task while spending as few Claude tokens as possible. Use when the user says orchestrate, delegate, "use antigravity/opencode", "have the agents do it", or asks for a multi-part build where workers can carry the bulk of the token load.
---

# Orchestrate: Opus advises, Antigravity + OpenCode build

You are the **advisor**: you plan, split, brief, supervise, review and integrate. The workers have large
subscription quotas; your tokens are the scarce ones. Push volume (reading big code, writing boilerplate,
tests, research, reviews) to workers. Keep judgement (design, interfaces, final review) for yourself.

Scripts live in `<S>` = `${CLAUDE_SKILL_DIR}\scripts`. Run them with PowerShell from the project root:
- `& "<S>\dispatch.ps1" -Agent agy|oc -Id <id> [-Model cheap|<name>]` (non-blocking)
- `& "<S>\wait.ps1" [-Ids a,b] [-Timeout 900] [-Any]` (prints result headers only)
Models/paths: `config.json` next to this file, overridden by `~\.claude\orchestrate.config.json` if present.

## Sessions and handoff (no interference between sessions)
- A SessionStart hook prints `.orch/HANDOFF.md`, still-running workers and unreviewed results. If they are
  absent from context, run `& "<S>\session-start.ps1"` first.
- Treat what it lists as owned: never re-dispatch a running id or touch its scope files. `dispatch.ps1`
  enforces this and refuses overlapping scopes; use `-Force` only when you confirmed the old worker is dead.
- Review the listed unreviewed results before building on them; don't redo finished tasks.
- **Keep `.orch/HANDOFF.md` current**: rewrite it (≤40 lines: Goal, Done, In flight, Next, Decisions)
  at the end of every orchestration turn and before the session stops or compacts. A fresh session
  must be able to continue from it alone.
- Task ids must be unique across sessions: prefix with a short date, e.g. `1204-api`.

## Workflow
1. **Plan (you, brief).** Split the goal into tasks with **disjoint file scopes**. Define shared interfaces
   (function signatures, API shapes, file names) up front so workers never need each other's code to start.
   Write `.orch/board.md`: one line per task `id | agent | scope files | depends-on | status`.
2. **Brief.** For each task write `.orch/tasks/<id>.md` (≤25 lines): Goal, Context (paths to read, not pasted
   code), Interface contract, **Scope:** exact files allowed, Done-when (test/build command). Dispatch adds the
   worker contract automatically; never repeat it.
3. **Dispatch in parallel**: independent tasks to both agents at once. Dependent tasks wait for upstream results.
4. **Work yourself meanwhile**: small edits (<~20 lines), glue code, config, the hardest piece, or the next
   briefs. Never touch a file a worker owns while it runs.
5. **Wait** with `wait.ps1 -Any` (run in background for long jobs). Read only the result header.
6. **Review cheaply**: `git diff --stat`, then only the hunks that matter; run the Done-when command yourself.
   For big diffs, dispatch a **cross-review** task to the *other* agent ("review files X against brief Y;
   report only defects with file:line") and read its ≤150-word verdict instead of the diff.
7. **Fix loop**: on blocked/failed or defects, write a short follow-up brief (`<id>-fix`) naming the exact
   defect, re-dispatch (prefer the same agent). After 2 failed rounds, do it yourself.
8. **Integrate & report** to the user: what each agent did, verification result, open issues.

## Routing
| Antigravity (`agy`, Gemini pro) | OpenCode (`oc`, Go models) | You (Opus) |
|---|---|---|
| Frontend/UI, web research, reading large codebases and summarising, browser-based testing, docs | Backend logic, tests, refactors, bulk mechanical edits, scripts, CLI tooling, code review | Architecture, interface contracts, tricky debugging, security-sensitive code, final review |
Models come from config.json (main, cheap, and an OpenCode fallback that is retried once if the main model
ends without a result); any OpenCode provider/model and any Antigravity tier or catalog id works. Use `-Model cheap` for trivial tasks (renames,
formatting, summaries). Balance load across both workers.

## Coordination between workers
- `.orch/board.md` (you own it) = who owns what; update statuses after each wait.
- `.orch/messages.md` = append-only notes between workers and you; `wait.ps1` shows the last 5.
  If a worker leaves a note for the other, pass it on through the next brief; don't relay chat.
- Sequential handoff: task B's brief points at `.orch/results/A.md` and A's files rather than pasting them.

## Token rules (strict)
- Never `cat` worker logs or whole changed files; log tails only on failure.
- Briefs reference paths; never paste large code into them.
- Don't re-verify what a passing test already proves.
- One `wait.ps1` call per checkpoint, not polling loops.

## Safety
- Workers run with auto-approval. Never brief them to push, deploy, publish, delete outside scope, handle
  secrets/credentials, or spend money; those stay with the user.
- Recommend `git init` + a commit before dispatch so every worker change can be diffed and reverted.
- Add `.orch/` to `.gitignore`.

## Troubleshooting
- agy: "did not start": open Antigravity and sign in once; dispatch auto-launches it afterward.
- oc failure: the tail of `.orch/logs/<id>.log` is shown by wait.ps1; check the model name with
  `opencode-cli.exe models`.
