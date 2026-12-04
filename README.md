# claude-orchestrate

**Claude plans and reviews. Antigravity and OpenCode do the heavy lifting, in parallel.**

A Claude Code plugin that turns Claude into an *advisor* supervising two worker agents:

- **Antigravity** (Google's agent IDE, Gemini models)
- **OpenCode** (any model it supports, e.g. OpenCode Go: DeepSeek, GLM, Kimi…)

Claude splits the job into tasks with non-overlapping files, briefs each worker, runs them at the same time,
does the hard bits itself, then reviews and integrates. Bulk tokens (reading code, boilerplate, tests,
research, cross-reviews) go to the subscriptions with big quotas; Claude's tokens go to judgement.

```
             ┌──────────── Claude (advisor) ────────────┐
             │ plan · brief · review · integrate         │
             └──────┬─────────────────────────┬──────────┘
          .orch/tasks/a.md            .orch/tasks/b.md
                    ▼                         ▼
             Antigravity (Gemini)      OpenCode (DeepSeek → GLM fallback)
                    │                         │
          .orch/results/a.md ◄─ messages.md ─► .orch/results/b.md
```

## Features
- **Parallel dispatch**, non-blocking; `wait` returns as soon as any worker finishes.
- **Token-lean protocol**: workers answer with a ≤150-word result header; Claude never reads their logs.
- **Scope guard**: refuses to dispatch a task whose files overlap a worker that is still running.
- **Session handoff**: a SessionStart hook shows `HANDOFF.md`, running workers and unreviewed results, so a
  new Claude session picks up without redoing or clobbering work.
- **Worker-to-worker notes** through an append-only `messages.md`.
- **Fallbacks**: OpenCode retries once on a fallback model; unknown Antigravity model ids fall back to the
  `pro`/`flash` tier.

## Requirements
- Windows with PowerShell 5.1+ (macOS/Linux not supported yet; PRs welcome)
- [Claude Code](https://claude.com/claude-code)
- [Antigravity](https://antigravity.google) installed and signed in (opened at least once)
- [OpenCode](https://opencode.ai) desktop app or CLI, signed in to a provider

## Install
In Claude Code:
```
/plugin marketplace add AhadIKK/claude-orchestrate
/plugin install orchestrate@claude-orchestrate
```
Then just ask: *"orchestrate this: build X"*.

### Configure models (optional)
Create `~/.claude/orchestrate.config.json` with any keys you want to override:
```json
{
  "oc_model": "opencode-go/deepseek-v4.1-flash",
  "oc_fallback": "opencode-go/glm-5.4",
  "agy_model": "pro",
  "agy_model_cheap": "flash"
}
```
- OpenCode model ids: run `opencode models`.
- Antigravity accepts `flash_lite`, `flash`, `pro`, or a catalog id (e.g. `gemini-4-hydrogen-tiered-high`).
- If OpenCode isn't at the desktop-app path, the script uses `opencode` from PATH, or set `oc_exe`.

## How it works
Everything is plain files in `<project>/.orch/` (add it to `.gitignore`):

| File | Written by | Purpose |
|---|---|---|
| `tasks/<id>.md` | Claude | brief: goal, `Scope:` files, done-when; worker contract appended automatically |
| `results/<id>.md` | worker | `STATUS / SUMMARY / FILES / VERIFY / NOTES` |
| `board.md` | Claude | who owns which files |
| `messages.md` | everyone | append-only notes between agents |
| `HANDOFF.md` | Claude | state for the next session |

Antigravity is driven through its local `agentapi` (`language_server.exe agentapi new-conversation`);
OpenCode through `opencode run --auto`.

## Caveats (read these)
- **Workers run with auto-approval.** They can edit files and run commands in your project. Use git and
  review diffs; the skill tells Claude never to brief them to push, deploy, or touch secrets.
- Antigravity's `agentapi` is not a documented public API and may change with app updates.
- Antigravity conversations started this way have no workspace attached; they still work on your project
  via absolute paths and show up in the Agent Manager as `orch-<task-id>`.

## License
MIT
