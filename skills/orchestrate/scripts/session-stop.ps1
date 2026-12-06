# Stop hook: enforces SKILL.md's mandatory handoff. If this session changed orchestration state (dispatch, verify,
# cancel, integrate... in .orch/events.jsonl) after .orch/HANDOFF.md was last written, Claude is asked to rewrite
# the handoff before it stops. Silent (zero tokens) everywhere else:
#   - projects without .orch/, and sessions that did no orchestration
#   - worker sessions (ORCH_TASK_ID is set for every dispatched worker)
#   - the second stop attempt (stop_hook_active), so it can never loop
$ErrorActionPreference = 'Stop'
try {
  if ($env:ORCH_TASK_ID) { exit 0 }
  $in = [Console]::In.ReadToEnd()
  $hook = if ($in.Trim()) { $in | ConvertFrom-Json } else { $null }
  if ($hook -and $hook.stop_hook_active) { exit 0 }
  $root = if ($hook -and $hook.cwd) { $hook.cwd } else { (Get-Location).Path }
  $orch = Join-Path $root '.orch'
  $events = Join-Path $orch 'events.jsonl'
  if (-not (Test-Path $events)) { exit 0 }

  # only activity from THIS session counts: after the session started and after the last handoff write
  $since = [datetime]::MinValue
  if ($hook -and $hook.transcript_path -and (Test-Path $hook.transcript_path)) { $since = (Get-Item $hook.transcript_path).CreationTime }
  $h = Join-Path $orch 'HANDOFF.md'
  if (Test-Path $h) { $hw = (Get-Item $h).LastWriteTime; if ($hw -gt $since) { $since = $hw } }
  if ((Get-Item $events).LastWriteTime -le $since) { exit 0 }

  $kinds = @{}
  foreach ($line in Get-Content $events -Tail 300) {
    try { $e = $line | ConvertFrom-Json } catch { continue }
    if (-not $e.t -or [datetime]$e.t -le $since) { continue }
    $kinds[$e.ev] = 1 + [int]$kinds[$e.ev]
  }
  if (-not $kinds.Count) { exit 0 }
  $what = ($kinds.Keys | Sort-Object | ForEach-Object { "$($kinds[$_]) $_" }) -join ', '
  $reason = "Orchestration state changed in this session after .orch/HANDOFF.md was last written ($what). " +
    'The orchestrate skill requires a handoff: rewrite .orch/HANDOFF.md now (at most 40 lines: Goal, Done, In flight, Next, Decisions) ' +
    'so a fresh session can continue from it alone, then finish your reply.'
  @{ decision = 'block'; reason = $reason } | ConvertTo-Json -Compress
  exit 0
} catch {
  exit 0   # a broken hook must never trap the user's session
}
