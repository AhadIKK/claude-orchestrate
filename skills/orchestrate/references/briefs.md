# Writing briefs

A brief is the worker's only context. Short, concrete, testable. ≤25 lines.

## Template
```markdown
# <id>: <one-line title>
Goal: <what must exist or change when done>
Context: <paths to read first; existing patterns to follow; results of earlier tasks, e.g. .orch/results/1204-api.md>
Interface: <exact signatures / routes / file names other tasks rely on>
Scope: <comma-separated files or folders this worker may edit>
Done-when: `<one command that exits 0 only when the task is done>` plus any extra condition in words
Notes: <constraints: no new dependencies, keep public API, etc.>
Depends-on: <optional: ids that must pass first; the task is queued until then>
Budget: <optional: e.g. 20m, 300k; over budget -> cancel or cheap-model retry>
Kind: <optional: tests | ui | backend | refactor | docs | research | review; feeds route.ps1>
Agent: <optional: oc | agy | claude | ...; who does it (dispatch -Agent and swarm.ps1 read it)>
Model: <optional: cheap | a model id the user gave or route.ps1 / models.ps1 -Test listed>
```

Rules:
- `Scope:` is enforced: dispatch refuses overlaps with running tasks, and the scope audit flags edits outside it.
  Use folders for broad work (`src/auth/`), files for narrow work.
- `Done-when:` must contain exactly one backticked command; `verify.ps1` runs it in the work directory
  with a timeout. Keep it fast and deterministic (a focused test file, a build of one package, a script run).
  It runs in PowerShell: avoid `&&` (Windows PowerShell 5.1); use `;` or a single command.
  Only the command goes in backticks: write output formats and examples on that line without them, or the
  check will try to run them. `dispatch.ps1` prints `check=<command>` and warns if it isn't a known command.
- Scope and the check command are snapshotted at dispatch. Editing the brief afterwards (by you or the worker)
  does not change what `verify.ps1` runs or audits; re-dispatch to change them.
- Point to files, don't paste them. Name the pattern to copy ("follow `src/routes/users.ts`").
- One deliverable per brief. If you write "and also", split it.

## Example: implementation task
```markdown
# 1204-auth-api: JWT login endpoint
Goal: POST /api/login returns a signed JWT for valid credentials, 401 otherwise.
Context: follow the route style in src/routes/users.ts; user lookup is src/db/users.ts:findByEmail.
Interface: export function login(req, res) from src/routes/auth.ts; token payload { sub, exp }.
Scope: src/routes/auth.ts, tests/auth.test.ts
Done-when: `npx vitest run tests/auth.test.ts` passes (cover success, wrong password, unknown user).
Notes: no new dependencies; read JWT_SECRET from process.env.
```

## Example: research / read-only task (dispatch with -ReadOnly)
```markdown
# 1204-map-billing: map the billing module
Goal: explain how an invoice is created end to end, for planning a refactor.
Context: start at src/billing/index.ts.
Scope: read-only
Done-when: result NOTES list the call chain as `file:function` steps and every external side effect.
```

## Example: fix brief after a failed check
```markdown
# 1204-auth-api-fix: wrong status on unknown user
Goal: unknown email must return 401 (currently 500, see CHECK output in .orch/results/1204-auth-api.check).
Scope: src/routes/auth.ts
Done-when: `npx vitest run tests/auth.test.ts` passes.
```
