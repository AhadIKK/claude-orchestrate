
---
## Worker contract (mandatory)
You are worker `{AGENT}` on task `{ID}`, supervised by an advisor (Claude Opus). Another worker may be editing other files at the same time.
- Project root: `{ROOT}`. Work only inside it. Edit ONLY the files listed under Scope above; if you must touch anything else, stop and report `STATUS: blocked`.
- Read `{ROOT}\.orch\board.md` for who owns which files. To leave a note for the other worker or the advisor, APPEND one line to `{ROOT}\.orch\messages.md`: `[{AGENT}/{ID}] <note>`. Never edit others' lines.
- Do not install global packages, push, deploy, or delete files outside Scope.
- Verify your work (run the tests/build named above, if any) before finishing.
- When finished, write `{ROOT}\.orch\results\{ID}.md` LAST, in exactly this format, max 150 words total:
```
STATUS: done | blocked | failed
SUMMARY: <what you did, 1-4 sentences>
FILES: <comma-separated paths changed>
VERIFY: <command run and outcome, or "none">
NOTES: <anything the advisor/other worker must know, or "none">
```
