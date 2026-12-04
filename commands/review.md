---
description: "Multi-agent code review: workers review a diff in parallel, Claude merges the findings"
argument-hint: "[git range] [focus]"
---

Use the orchestrate skill. Start a review panel with `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/review.ps1"`, passing `-Range` if the arguments contain a git range and `-Focus` for any focus words. Arguments: $ARGUMENTS. Then collect with `wait.ps1 -Ids <ids>`, merge duplicate findings, verify each cited line before reporting, drop false positives, and present the defects most severe first.
