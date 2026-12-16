---
description: "Dispatch several briefs at once, each to its own worker and model (a swarm)"
argument-hint: "[task ids, comma-separated | plan]"
---

Use the orchestrate skill. A swarm runs several tasks at the same time, each on the worker and model its brief names.

1. Make sure each brief in `.orch/tasks/` has `Agent:` (oc, agy, claude, ...) and, if needed, `Model:` (`cheap` or an id). Only write a model id the user gave, `route.ps1` recommended, or `models.ps1 -Test` listed as working; never pick paid ids yourself. Leave `Model:` out to use the user's configured model.
2. Run `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/swarm.ps1" -Plan` (add `-Id a,b,c` if the user named tasks; otherwise every brief not dispatched yet). Show the user the plan table. If it says NOT STARTED, fix the listed problems (split overlapping scopes, add Depends-on, fix the agent or model) and plan again.
3. If the argument is `plan`, stop there. Otherwise run the same command without `-Plan`, then follow the skill's wait / verify / integrate loop for the started tasks.
