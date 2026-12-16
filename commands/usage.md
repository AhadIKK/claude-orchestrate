---
description: "Where the OpenCode allowance went: worker usage per model and task, share of the Go 5-hour window, limits hit"
argument-hint: "[hours, default 5]"
---

Run `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/usage.ps1"` (add `-Hours <n>` if the user gave a number) and show the user its tables. Point out the model that used the largest share of the Go 5-hour window, and any active usage limit with its reset time. These are estimates from OpenCode's published prices; the exact allowance left is on the Go page of the OpenCode console, which needs the user's own login. If an expensive Go model is in their config, suggest `/orchestrate:models` (cheapest Go models are listed first) but change nothing unless they ask.
