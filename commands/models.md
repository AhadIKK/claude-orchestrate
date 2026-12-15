---
description: "Show which models the workers use, and switch OpenCode between free and Go models (or pick any model)"
argument-hint: "[free | go | test | <opencode model id>]"
---

Run `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/models.ps1"` with options chosen from the user's words in `$ARGUMENTS`:

- nothing: no options. Show the output: the models each worker uses now, and the OpenCode models this account can use (free / Go / other).
- `free`: `-Use free` (OpenCode back to the plugin's free models).
- `test`: `-Test` (sends each free model a one-word prompt; lists which answer, fastest first). Add `-Save` only if the user asks to use that order; it becomes the fallback order (`oc_free_models`). This takes up to a minute.
- `go`: `-Use go` (OpenCode on the paid Go plan models; the script refuses if the account has no Go access).
- a model id: `-Model <id>`; also `-Cheap <id>` or `-Fallback <id>` if the user says which slot. For Antigravity use `-Agy <tier>` / `-AgyCheap <tier>` (`flash_lite`, `flash`, `pro`).

Only switch when the user asked to; never choose a paid model on your own. After a switch, report the `SET` lines and the new "Workers use now" table. If the script refuses an id, show its message and the list of usable models.
