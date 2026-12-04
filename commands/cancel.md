---
description: "Cancel a running orchestrated task"
argument-hint: "<task-id>"
---

Run `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/cancel.ps1" -Id $ARGUMENTS` from the project root, report the outcome, and update .orch/board.md and .orch/HANDOFF.md.
