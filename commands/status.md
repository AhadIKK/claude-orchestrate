---
description: "Show the state of every orchestrated task in this project"
---

Run `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/status.ps1"` from the project root and show the table. Point out anything stalled, dead, failed, or with a failing check, and suggest the next action. For a live view, tell the user they can run the same script with `-Watch` in a terminal.
