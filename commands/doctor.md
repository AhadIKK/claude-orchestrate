---
description: "Preflight check for orchestrate: CLIs installed, signed in, models valid, git state"
argument-hint: "[-Deep]"
---

Run `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/doctor.ps1" $ARGUMENTS` from the project root. Summarise the result in a few lines; for every `[XX]` give the concrete fix.
