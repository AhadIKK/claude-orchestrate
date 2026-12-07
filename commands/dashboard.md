---
description: "Generate and open the HTML dashboard for orchestrated tasks"
---

Run `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/dashboard.ps1" -Open` from the project root and report the path to `.orch/dashboard.html`. For live regeneration every 5 seconds while the browser auto-refreshes, tell the user they can run the same script with `-Watch` in a terminal.
