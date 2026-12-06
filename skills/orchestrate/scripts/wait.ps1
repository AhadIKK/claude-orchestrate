<#
Wait for tasks and print one compact block per finished task: result header + independent CHECK/SCOPE lines.
Prints only messages.md lines no earlier wait has shown (count kept in .orch/logs/messages.seen), then
regenerates the task table in .orch/board.md (board.ps1) before returning.
  -Ids a,b     task ids (default: every task still running, or finished but not yet checked)
  -Timeout s   seconds to wait (0 = report current state only). Default 900.
  -Any         return as soon as one task finishes, dies or stalls (lets the advisor react early)
  -NoRetry     don't auto re-dispatch dead workers
Dead workers (crashed, or silent longer than dead_minutes) are re-dispatched up to max_retries times.
#>
param([string[]]$Ids, [int]$Timeout = 900, [switch]$Any, [switch]$NoRetry, [string]$Root = (Get-Location).Path)
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$Root = (Resolve-Path $Root).Path
$orch = Join-Path $Root '.orch'

# Regenerate .orch/board.md once per wait (never let a board problem hide the task state).
function Update-Board {
  try { & "$PSScriptRoot/board.ps1" -Root $Root | Out-Null } catch { }
}

# Print only messages.md lines that earlier waits have not shown yet. The line count already shown is
# kept in .orch/logs/messages.seen, so a second wait does not repeat the same notes.
function Show-NewMessages {
  $msgs = Join-Path $orch 'messages.md'
  $seenFile = Join-Path $orch 'logs/messages.seen'
  $lines = @(Get-Content $msgs -ErrorAction SilentlyContinue)
  $seen = 0
  if (Test-Path $seenFile) {
    $v = Get-Content $seenFile -Raw -ErrorAction SilentlyContinue
    if ("$v" -match '^\s*(\d+)') { $seen = [int]$Matches[1] }
  }
  if ($seen -gt $lines.Count) { $seen = 0 }   # messages.md was shortened or rewritten
  $new = @()
  if ($lines.Count -gt $seen) { $new = @($lines[$seen..($lines.Count - 1)] | Where-Object { $_ -match '^\[' }) }
  if ($new.Count) {
    '-- recent messages:'
    $new | Select-Object -First 10
    if ($new.Count -gt 10) { "... $($new.Count - 10) more in .orch/messages.md" }
  }
  try {
    New-Item -ItemType Directory -Force (Split-Path $seenFile -Parent) | Out-Null
    Set-Content $seenFile $lines.Count -Encoding ascii
  } catch { }
}

if (-not (Test-Path "$orch/tasks")) { 'No .orch/tasks in this project.'; Update-Board; return }
if (-not $Ids) {
  $Ids = Get-AllTasks $orch $cfg | Where-Object {
    $_.State -in 'running', 'stalled', 'dead' -or ($_.Meta -and $_.State -ne 'cancelled' -and -not (Test-Path "$orch/results/$($_.Id).check"))
  } | ForEach-Object Id
}
$Ids = @($Ids | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if (-not $Ids.Count) { 'Nothing to wait for.'; Update-Board; return }

function Show-Result([string]$id, $st) {
  $res = Join-Path $orch "results/$id.md"
  "== $id [$($st.Agent) $($st.Model)] $($st.State.ToUpper())"
  $lines = @(Get-Content $res -ErrorAction SilentlyContinue)
  $lines | Select-Object -First 40 | Where-Object { $_ -match '^(SUMMARY|FILES):' } |
    ForEach-Object { if ($_.Length -gt 600) { $_.Substring(0, 600) + '...' } else { $_ } }
  # NOTES may run over several lines: print the NOTES line plus the lines that follow it.
  $ni = -1
  for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match '^NOTES:' -and $lines[$i] -notmatch '^NOTES:\s*none\s*$') { $ni = $i; break }
  }
  if ($ni -ge 0) {
    $cont = New-Object System.Collections.ArrayList
    for ($j = $ni + 1; $j -lt $lines.Count; $j++) {
      if ($lines[$j] -match '^\s*$') {
        $next = $null
        for ($k = $j + 1; $k -lt $lines.Count; $k++) { if ($lines[$k] -notmatch '^\s*$') { $next = $lines[$k]; break } }
        if (-not $next -or $next -match '^([A-Z][A-Z0-9 _-]{0,24}:|#)') { break }
      }
      [void]$cont.Add($lines[$j])
    }
    $head = $lines[$ni]
    if ($head.Length -gt 300) { $head = $head.Substring(0, 300) + '...' }
    $head
    $cont | Select-Object -First 20 | ForEach-Object { if ($_.Length -gt 300) { $_.Substring(0, 300) + '...' } else { $_ } }
    if ($cont.Count -gt 20) { "... ($($cont.Count - 20) more lines in .orch/results/$id.md)" }
  }
  if ($st.State -ne 'cancelled') {
    $chk = Join-Path $orch "results/$id.check"
    # re-verify when the result was rewritten after the last check (a stale check would describe the old result)
    $stale = -not (Test-Path $chk) -or ((Test-Path $res) -and (Get-Item $res).LastWriteTimeUtc -gt (Get-Item $chk).LastWriteTimeUtc)
    if ($stale) { & "$PSScriptRoot/verify.ps1" -Id $id -Root $Root } else { Get-Content $chk }
  }
}

$deadline = (Get-Date).AddSeconds($Timeout)
$done = @{}; $warned = @{}; $events = 0
while ($true) {
  foreach ($id in $Ids) {
    if ($done[$id]) { continue }
    $st = Get-TaskState $orch $id $cfg
    switch ($st.State) {
      { $_ -in 'done', 'blocked', 'failed', 'cancelled' } { Show-Result $id $st; $done[$id] = 1; $events++ }
      'dead' {
        $m = $st.Meta
        if (-not $NoRetry -and [int]$m.retries -lt [int]$cfg.max_retries) {
          $model = if ($m.model -and $m.model -ne '(agent default)') { $m.model } else { '' }
          "== $id [$($m.agent)] DEAD (idle $($st.IdleMin)m) -> retry $([int]$m.retries + 1)/$($cfg.max_retries)"
          Get-LogTail (Join-Path $orch "logs/$id.log") 3 | ForEach-Object { "   $_" }
          try { & "$PSScriptRoot/dispatch.ps1" -Agent $m.agent -Id $id -Model $model -Root $Root -Force -Retry -Worktree:([bool]$m.worktree) -ReadOnly:([bool]$m.readonly) }
          catch { "   retry failed: $($_.Exception.Message)"; $done[$id] = 1 }
        } else {
          "== $id [$($m.agent) $($m.model)] DEAD (no result; idle $($st.IdleMin)m). Log tail:"
          Get-LogTail (Join-Path $orch "logs/$id.log") 6 | ForEach-Object { "   $_" }
          Write-Event $orch @{ ev = 'dead'; id = $id }
          $done[$id] = 1
        }
        $events++
      }
      'stalled' {
        if (-not $warned[$id]) { "!! $id [$($st.Agent)] stalled: no activity for $($st.IdleMin)m (still alive). Consider cancel.ps1 -Id $id"; $warned[$id] = 1; $events++ }
      }
      'pending' { "?? $id was never dispatched"; $done[$id] = 1 }
    }
  }
  $left = @($Ids | Where-Object { -not $done[$_] })
  if (-not $left.Count -or ($Any -and $events) -or (Get-Date) -ge $deadline) { break }
  Start-Sleep 5
}
if ($left.Count) { "PENDING: " + (($left | ForEach-Object { $s = Get-TaskState $orch $_ $cfg; "$_ ($($s.State), idle $($s.IdleMin)m)" }) -join ', ') }
Update-Board
Show-NewMessages
