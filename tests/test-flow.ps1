# End-to-end flow test: dispatch.ps1 -> wait.ps1 -> verify.ps1 against the mock worker.
# One throwaway repo per scenario. Runs on Windows PowerShell 5.1 and pwsh 7.
# Scenarios:
#  1 ok + passing Done-when      -> CHECK: pass, SCOPE: ok
#  2 ok + failing Done-when      -> CHECK: FAIL
#  3 badscope                    -> SCOPE: OUTSIDE scope naming outside-<id>.txt
#  4 stdout (no result file)     -> result recovered; wait shows DONE + SUMMARY
#  5 -ReadOnly dispatch          -> no files changed, SCOPE: ok
#  6 tamper                      -> CHECK still runs the dispatch snapshot (the original failing command)
#  7 two disjoint tasks finish; an overlapping dispatch is refused while a Mock: hang runs (then cancel it)
#  8 blocked                     -> wait shows BLOCKED
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/_lib/harness.ps1"

# Waits until a task's result file is complete (STATUS + SUMMARY) and returns whether it exists.
function Wait-Result([string]$Repo, [string]$Id, [int]$Seconds = 60) {
  $res = Join-Path $Repo ".orch/results/$Id.md"
  $null = Wait-Until {
    if (-not (Test-Path $res)) { return $false }
    $text = Get-Content $res -Raw -ErrorAction SilentlyContinue
    [bool](($text -match '(?m)^STATUS:') -and ($text -match '(?m)^SUMMARY:'))
  } $Seconds
  Test-Path $res
}

function Start-Task([string]$Repo, [string]$Id, [switch]$ReadOnly) {
  if ($ReadOnly) { Invoke-Orch 'dispatch.ps1' -Agent mock -Id $Id -Root $Repo -ReadOnly }
  else { Invoke-Orch 'dispatch.ps1' -Agent mock -Id $Id -Root $Repo }
}

function Show-Tasks([string]$Repo, [string[]]$Ids) {
  Invoke-Orch 'wait.ps1' -Ids ($Ids -join ',') -Timeout 0 -Root $Repo
}

function Get-GitStatus([string]$Repo) {
  $git = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $git) { return @('(git missing)') }
  @(& $git.Source -C $Repo status --porcelain 2>$null)
}

try {
  Use-MockAgent

  # ---- 1. ok + passing Done-when -> CHECK: pass, SCOPE: ok ----
  $repo = New-TestRepo
  New-Brief $repo 'flow1' @('Mock: ok', 'Scope: src/a.txt', 'Done-when: `exit 0`')
  $out = Start-Task $repo 'flow1'
  Assert-Contains $out 'DISPATCHED mock flow1' '1: dispatch prints DISPATCHED'
  Assert-True (Wait-Result $repo 'flow1') '1: worker wrote a result'
  $w = Show-Tasks $repo @('flow1')
  Assert-Contains $w 'DONE' '1: wait shows DONE'
  Assert-Contains $w 'CHECK: pass' '1: passing Done-when gives CHECK: pass'
  Assert-Contains $w 'SCOPE: ok' '1: in-scope edit gives SCOPE: ok'

  # ---- 2. ok + failing Done-when -> CHECK: FAIL ----
  $repo = New-TestRepo
  New-Brief $repo 'flow2' @('Mock: ok', 'Scope: src/b.txt', 'Done-when: `exit 1`')
  $out = Start-Task $repo 'flow2'
  Assert-Contains $out 'DISPATCHED mock flow2' '2: dispatch prints DISPATCHED'
  Assert-True (Wait-Result $repo 'flow2') '2: worker wrote a result'
  $w = Show-Tasks $repo @('flow2')
  Assert-Contains $w 'CHECK: FAIL' '2: failing Done-when gives CHECK: FAIL'
  Assert-NotContains $w 'CHECK: pass' '2: check does not pass'

  # ---- 3. badscope -> SCOPE: OUTSIDE scope naming outside-<id>.txt ----
  $repo = New-TestRepo
  New-Brief $repo 'flow3' @('Mock: badscope', 'Scope: good.txt', 'Done-when: `exit 0`')
  $out = Start-Task $repo 'flow3'
  Assert-Contains $out 'DISPATCHED mock flow3' '3: dispatch prints DISPATCHED'
  Assert-True (Wait-Result $repo 'flow3') '3: worker wrote a result'
  $w = Show-Tasks $repo @('flow3')
  Assert-Contains $w 'SCOPE: OUTSIDE scope' '3: out-of-scope write is reported'
  Assert-Contains $w 'outside-flow3.txt' '3: SCOPE names outside-<id>.txt'

  # ---- 4. stdout (no result file) -> recovered result; wait shows DONE + SUMMARY ----
  $repo = New-TestRepo
  New-Brief $repo 'flow4' @('Mock: stdout', 'Scope: out/s.txt', 'Done-when: `exit 0`')
  $out = Start-Task $repo 'flow4'
  Assert-Contains $out 'DISPATCHED mock flow4' '4: dispatch prints DISPATCHED'
  Assert-True (Wait-Result $repo 'flow4') '4: result recovered from worker stdout'
  $w = Show-Tasks $repo @('flow4')
  Assert-Contains $w 'DONE' '4: wait shows DONE'
  Assert-Contains $w 'SUMMARY: mock worker ran mode stdout for flow4.' '4: wait shows the recovered SUMMARY'

  # ---- 5. -ReadOnly dispatch with Scope: read-only -> no files changed, SCOPE: ok ----
  $repo = New-TestRepo
  New-Brief $repo 'flow5' @('Mock: ok', 'Scope: read-only', 'Done-when: `exit 0`')
  $out = Start-Task $repo 'flow5' -ReadOnly
  Assert-Contains $out 'DISPATCHED mock flow5' '5: dispatch prints DISPATCHED'
  Assert-True (Wait-Result $repo 'flow5') '5: worker wrote a result'
  $w = Show-Tasks $repo @('flow5')
  Assert-Contains $w 'SCOPE: ok' '5: read-only task gives SCOPE: ok'
  $status = @(Get-GitStatus $repo)
  Assert-True ($status.Count -eq 0) "5: read-only dispatch changed no tracked files (got: $($status -join ', '))"

  # ---- 6. tamper -> CHECK still runs the dispatch snapshot (original failing command) ----
  $repo = New-TestRepo
  New-Brief $repo 'flow6' @('Mock: tamper', 'Scope: t.txt', 'Done-when: `exit 1`')
  $out = Start-Task $repo 'flow6'
  Assert-Contains $out 'DISPATCHED mock flow6' '6: dispatch prints DISPATCHED'
  Assert-True (Wait-Result $repo 'flow6') '6: worker wrote a result'
  $w = Show-Tasks $repo @('flow6')
  Assert-Contains $w 'CHECK: FAIL (exit 1)' '6: CHECK runs the original failing command from the dispatch snapshot'
  Assert-NotContains $w 'CHECK: pass' '6: tampered brief does not make CHECK pass'

  # ---- 7. two disjoint tasks finish; a third overlapping dispatch is refused while one runs ----
  $repo = New-TestRepo
  New-Brief $repo 'flow7a' @('Mock: ok', 'Scope: a/one.txt', 'Done-when: `exit 0`')
  New-Brief $repo 'flow7b' @('Mock: ok', 'Scope: b/two.txt', 'Done-when: `exit 0`')
  $null = Start-Task $repo 'flow7a'
  $null = Start-Task $repo 'flow7b'
  Assert-True ((Wait-Result $repo 'flow7a') -and (Wait-Result $repo 'flow7b')) '7: disjoint tasks both finish'
  $w = Show-Tasks $repo @('flow7a', 'flow7b')
  Assert-True ($w -match '(?m)^== flow7a \[mock.*\] DONE') '7: flow7a is DONE'
  Assert-True ($w -match '(?m)^== flow7b \[mock.*\] DONE') '7: flow7b is DONE'

  New-Brief $repo 'flow7hang' @('Mock: hang', 'Scope: shared/', 'Done-when: `exit 0`')
  New-Brief $repo 'flow7deny' @('Mock: ok', 'Scope: shared/other.txt', 'Done-when: `exit 0`')
  $null = Start-Task $repo 'flow7hang'
  $deny = $null
  try {
    $deny = Start-Task $repo 'flow7deny'
  } finally {
    $cancel = Invoke-Orch 'cancel.ps1' -Id 'flow7hang' -Root $repo
  }
  Assert-Contains $deny 'Scope conflict with running task' '7: overlapping dispatch is refused while a task runs'
  Assert-True (-not (Test-Path (Join-Path $repo '.orch/results/flow7deny.md'))) '7: refused task never produced a result'
  Assert-Contains $cancel 'CANCELLED flow7hang' '7: Mock: hang task is cancelled'

  # ---- 8. blocked -> wait shows BLOCKED ----
  $repo = New-TestRepo
  New-Brief $repo 'flow8' @('Mock: blocked', 'Scope: blocked.txt', 'Done-when: `exit 0`')
  $out = Start-Task $repo 'flow8'
  Assert-Contains $out 'DISPATCHED mock flow8' '8: dispatch prints DISPATCHED'
  Assert-True (Wait-Result $repo 'flow8') '8: worker wrote a result'
  $w = Show-Tasks $repo @('flow8')
  Assert-Contains $w 'BLOCKED' '8: wait shows BLOCKED'
} finally {
  Remove-TestRepos
}

Complete-Test 'flow dispatch -> wait -> verify end-to-end scenarios'
