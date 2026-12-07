<#
Cancel a running task. CLI workers are killed (whole process tree). Antigravity has no kill API: the
conversation is told to stop and the task is released; stop it in Antigravity's Agent Manager if it keeps going.
Worktrees are kept for inspection; remove them with integrate.ps1 -Id <id> -Discard.
#>
param([Parameter(Mandatory)][string]$Id, [string]$Root = (Get-Location).Path, [string]$Reason = 'cancelled by advisor')
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$orch = Get-OrchDir $Root
$meta = Get-Meta $orch $Id
if (-not $meta) { throw "No dispatch record for '$Id'." }
$state = (Get-TaskState $orch $Id $cfg).State
if ($state -eq 'cancelled') { "ALREADY CANCELLED $Id"; return }
# A finished task keeps its result (SUMMARY/FILES/check); only leftover processes are stopped.
$finished = $state -in 'done', 'blocked', 'failed'
$note = ''
if ($meta.pid -and (Test-ProcessAlive $meta.pid $meta)) {
  if ($script:OnWindows) { taskkill /PID $meta.pid /T /F 2>&1 | Out-Null }
  else { Get-Process | Where-Object { $_.Parent.Id -eq $meta.pid } | Stop-Process -Force -ErrorAction SilentlyContinue; Stop-Process -Id $meta.pid -Force }
  for ($i = 0; $i -lt 20 -and (Test-ProcessAlive $meta.pid $meta); $i++) { Start-Sleep -Milliseconds 250 }
  $note = if (Test-ProcessAlive $meta.pid $meta) { 'kill sent but process still alive; check Task Manager' } else { 'worker process tree killed' }
} elseif ($meta.conv -and -not $finished) {
  try {
    $c = Connect-Agy $cfg -NoStart
    $r = $null
    try { $r = Invoke-AgyRpc $c 'ForceStopCascadeTree' @{ conversationId = $meta.conv } } catch {}
    if ($r -and (@($r.stoppedConversationIds) -contains $meta.conv)) { $note = 'Antigravity conversation force-stopped' }
    else {   # older/newer app versions: fall back to asking the agent to stop
      & $c.Exe @($c.Pre) send-message $meta.conv "STOP. Task $Id was cancelled by the advisor. Make no further changes." 2>&1 | Out-Null
      $note = 'stop message sent to Antigravity conversation (force-stop unavailable; verify in Agent Manager)'
    }
  } catch { $note = "could not reach Antigravity ($($_.Exception.Message)); stop it in Agent Manager" }
} else { $note = 'worker was not running' }
if ($finished) {
  Write-Event $orch @{ ev = 'cancel'; id = $Id; note = "already $state; $note" }
  "NOT CANCELLED ${Id}: it already finished ($state); result kept" + $(if ($note -ne 'worker was not running') { " (leftover: $note)" } else { '' })
  return
}
@"
STATUS: cancelled
SUMMARY: $Reason. $note.
FILES: unknown
VERIFY: none
NOTES: none
"@ | Set-Content (Join-Path $orch "results/$Id.md") -Encoding utf8
# marker wins over any result a straggling worker might still write
Set-Content (Join-Path $orch "logs/$Id.cancelled") (Get-Date).ToString('o') -Encoding utf8
Write-Event $orch @{ ev = 'cancel'; id = $Id; note = $note }
if (-not $env:ORCH_NO_BOARD) { try { & "$PSScriptRoot/board.ps1" -Root $Root | Out-Null } catch { } }   # keep .orch/board.md current
"CANCELLED $Id ($note)" + $(if ($meta.worktree) { "; worktree kept at $($meta.workdir)" } else { '' })
