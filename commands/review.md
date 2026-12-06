---
description: "Multi-agent code review: workers review a diff in parallel, Claude merges the findings"
argument-hint: "[git range] [focus]"
---

Use the orchestrate skill. Start a review panel with `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/review.ps1"`, passing `-Range` if the arguments contain a git range and `-Focus` for any focus words. Reviewers are picked automatically (every available agent among oc, agy and the optional CLIs, max 3, printed as `REVIEWERS:`); pass `-Agents` only if the user names agents. Arguments: $ARGUMENTS. Then collect with `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/wait.ps1" -Ids <ids>` using the ids from its `REVIEW IDS:` line, merge duplicate findings, verify each cited line before reporting, drop false positives, and present the defects most severe first.
