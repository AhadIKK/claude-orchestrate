---
description: "Bring a -Worktree task's work home: commit it on orch/<id> and merge it, or keep or discard it"
argument-hint: "<id> [--no-merge|--discard]"
---

Arguments: $ARGUMENTS. The first argument is the task id. Run `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/integrate.ps1" -Id <id>` from the project root, adding `-NoMerge` for `--no-merge` (commit on `orch/<id>` only, keep the worktree for review) or `-Discard` for `--discard`.

`--discard` deletes the worktree and branch and the work cannot be recovered: before running it, tell the user what will be lost (`git -C <worktree> status --short` and `git log HEAD..orch/<id> --oneline`) and run it only after they confirm. Never add `-Force` unless the user asks for it.

Show the result line. Then:
- NOT VERIFIED: the task's check did not pass (or never ran). Show the check line; run `wait.ps1`/`verify.ps1` or brief a fix task. Use `-Force` only if the user explicitly accepts unverified work.
- MERGED: report the `POST-MERGE CHECK` line. On `FAIL` the merge is kept: show the output and offer a fix task or `git revert -m 1 HEAD` (ask before reverting).
- NOTHING TO MERGE: done.
- COMMITTED (`--no-merge`): show `git diff HEAD...orch/<id> --stat` and offer to merge with a plain `/orchestrate:integrate <id>`.
- CONFLICT: the merge was aborted and the worktree and branch are kept. List the conflicting files and offer the choices: resolve by hand (`git merge --no-ff orch/<id>`, fix, commit, then integrate again or discard), or brief a fix task for a worker that owns those files.
- FAILED: nothing was deleted. Explain the git error shown (a pre-commit hook, commit signing, no git identity, or uncommitted local changes in the main tree that the merge would overwrite), say how to fix that cause, then run the same command again.
- UNCOMMITTED changes remain: inspect the listed worktree, then run integrate again.
- "still running" or "stalled": wait for the task or cancel it first.
