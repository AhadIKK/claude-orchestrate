---
description: "Archive finished orchestrated tasks out of .orch (running and unintegrated worktree tasks are kept)"
argument-hint: "[days] [--whatif]"
---

Run `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/clean.ps1"` from the project root. Arguments: $ARGUMENTS. Pass a number as `-Days <n>` (archive only tasks finished at least that many days ago) and `--whatif` as `-WhatIf` (print only, move nothing). Show the output. Finished tasks go to `.orch/archive/<timestamp>/`; nothing is deleted. For any "keep <id>: worktree not integrated" line, suggest `/orchestrate:integrate <id>` first; tasks kept as running or stalled need `wait` or `cancel`.
