# Routing and model choice

## Who does what
| Antigravity (`agy`) | OpenCode (`oc`) | Optional CLIs (`codex`, `gemini`, `aider`, `claude`) | You (advisor) |
|---|---|---|---|
| Frontend/UI, web research, reading and summarising large codebases, docs | Backend logic, tests, refactors, bulk mechanical edits, scripts, CLI tooling | Extra parallel capacity; a different model family for reviews | Architecture, interfaces, tricky debugging, security-sensitive code, final review |

- Balance load: keep both main workers busy; don't queue everything on one.
- Do it yourself when writing the brief would cost more than the change (< ~20 lines) or the task needs
  judgement you can't specify crisply.
- Optional CLIs only work if installed (see `doctor.ps1`). Their command lines in config.json are starting
  points; adjust flags for your installed versions.

## Models
- Each agent has `model` (normal) and `model_cheap` (`-Model cheap`), plus an optional `fallback` that is
  tried once if the main model ends without writing a result (OpenCode: `oc_model`, `oc_model_cheap`,
  `oc_fallback`; Antigravity: `agy_model`, `agy_model_cheap`).
- Use `-Model cheap` for renames, formatting, summaries, simple docs, read-only research digests.
- Empty model = the agent's own default. Override any key in `~/.claude/orchestrate.config.json`.
- **Don't pick model ids yourself.** Omit `-Model` (or a brief's `Model:` line) (the user's configured model) or use `-Model cheap`. Pass an
  explicit id only when the user names one or `route.ps1` recommends one, or `models.ps1 -Test` listed it as working. Never copy ids from docs or examples:
  `opencode-go/*` models need a paid plan the user may not have. Dispatch skips OpenCode models the account can't use
  and falls back to a free one; if it prints that warning, tell the user rather than retrying with another id.
- Antigravity accepts `flash_lite`, `flash`, `pro` or a catalog id; unknown ids fall back to the tier.
- **OpenCode Go allowance.** Every paid Go model draws on one allowance, at very different rates: `models.ps1` lists them
  cheapest first (steps per 5-hour window, from OpenCode's prices). Dispatch drops a Go fallback that costs over 3x the
  main model, never falls back from free to paid, skips Go after a usage-limit error until it resets, and adds a free
  last resort. A worker that stops cleanly without a result is not retried on another model: fix the brief.
  Read-only tasks can't create files, so their Done-when check must not need one. `usage.ps1` shows where it went.

## Swarms (several workers, several models)
- Give each brief an `Agent:` line (and `Model:` only per the rule above), then `swarm.ps1 -Plan`: it checks the whole batch
  (scopes, agents, models, Depends-on) before anything starts. Show the plan, then run it without `-Plan`.
- Mix workers by what they are good at (table above); a different model family per task also catches different mistakes.
- Free OpenCode models are rate-limited per account. Without a `Model:` line, swarm spreads OpenCode tasks over the
  working free models (`oc_free_models`, at most `swarm_per_model` = 2 each); refresh that list with `/orchestrate:models test save`.

## Shared tree or worktree?
| Use the shared tree (default) | Use `-Worktree` |
|---|---|
| Small/medium tasks with clear, disjoint scopes | Broad refactors, risky experiments, scopes you can't pin down |
| Tasks that need each other's fresh output soon | Two attempts at the same problem (compare, keep one) |
| Faster: no merge step | Needs a git repo with a commit; integrate with `integrate.ps1` |

Worktrees don't isolate runtime state (ports, databases, `.env`): avoid parallel tasks that start the same server.

## Review panel
`review.ps1 -Range <a..b>` sends the same read-only review to several workers. Read each result's NOTES,
merge duplicates, drop false positives (check the cited line), and turn real defects into fix briefs.
Reviewing with a *different* model family than the one that wrote the code catches the most.
