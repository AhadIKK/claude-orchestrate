# Troubleshooting

| Symptom | Fix |
|---|---|
| `doctor.ps1` shows `[XX]` | Follow the message; most are "not installed", "not signed in" or a model id not in `opencode models`. |
| `Antigravity is not running and did not start` | Open Antigravity once and sign in; dispatch starts it automatically afterwards. Set `agy_app` if it is installed elsewhere. |
| `Antigravity agentapi not found` | Set `agy_ls` (path to `language_server(.exe)`) in `~/.claude/orchestrate.config.json`. |
| `Scope conflict with running task` | Wait for it, give your task a disjoint scope, use `-Worktree`, or `cancel.ps1` the old task. |
| `Brief has no 'Scope:' line` | Add `Scope: <files>` or `Scope: read-only` (then dispatch with `-ReadOnly`). |
| `!! <id> stalled` | Worker alive but silent for `stall_minutes`. Long model thinking is normal; if it persists, `cancel.ps1` and re-brief smaller. |
| `DEAD ... -> retry` | Worker crashed or went silent for `dead_minutes`; it is re-dispatched up to `max_retries`. The log tail shows why. |
| `CHECK: FAIL` but worker said done | The Done-when command failed when run independently. Write a fix brief quoting the CHECK line. |
| `SCOPE: OUTSIDE scope` | A file changed outside the brief's scope. Could be the worker, you, or the user; inspect with `git diff -- <file>`. |
| OpenCode exits without result | The fallback model is tried once (if configured). Check the model id and provider login (`opencode auth login`). |
| Antigravity task never finishes | Check the `orch-<id>` conversation in Agent Manager; it may be waiting for a confirmation in the UI. `cancel.ps1` force-stops it. |
| `cancel` says "stop message sent (force-stop unavailable)" | Your Antigravity version lacks the force-stop RPC; stop the conversation in Agent Manager. |
| Two tasks' dev servers collide | Each task has its own port block (`ORCH_PORT_BASE` .. +9) and `ORCH_TMP`; make sure the brief's commands use them. |
| `CONFLICT merging orch/<id>` | Merge was aborted; resolve with git manually or brief a fix task in the worktree. |
| Optional CLI flags rejected | CLI versions differ; adjust `args` / `readonly_args` for that agent in your user config. |
| macOS/Linux | Experimental: needs PowerShell 7 (`pwsh`). Set `agy_ls`, `agy_app` and `oc_exe` for your install paths. The SessionStart hook calls Windows PowerShell, so run `session-start.ps1` manually there. |
