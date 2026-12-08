---
description: "Open the cross-project page of every orchestrate worker session, running and past"
---

Run `powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_PLUGIN_ROOT}/skills/orchestrate/scripts/sessions.ps1" -Open` and report the page path it prints (`~/.claude/orchestrate/sessions.html`). It lists every worker dispatched from any project (running, queued, done, failed, dead, cancelled) plus verified tasks whose files were archived. A project registers itself on its first dispatch; to add an older project, run the script with `-Add <project root>`. For live updates, tell the user they can run it with `-Watch` in a terminal (the page then reloads itself every 10 seconds; without -Watch it is a snapshot).
