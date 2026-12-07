# Dependency tests: a brief "Depends-on: id1, id2" line queues the task until every dep is
# verified-good (result STATUS: done + CHECK: pass/none). wait.ps1 releases it, refuses to release a
# refused dispatch (scope guard), blocks the dependent when a dep fails, and refuses a cycle or a dep
# with no brief. A chain A -> B -> C must complete with one wait call.
# Runs on Windows PowerShell 5.1 and PowerShell 7; uses the mock worker, no real agents.
# Usage: pwsh -NoProfile -File tests/test-deps.ps1
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/_lib/harness.ps1"
Remove-Item Env:ORCH_NO_BOARD -ErrorAction SilentlyContinue   # this test checks the board
$onWindows = ($env:OS -eq 'Windows_NT')

function Get-TestMeta([string]$repo, [string]$id) {
  $f = Join-Path $repo ".orch/logs/$id.meta.json"
  if (Test-Path $f) { try { Get-Content $f -Raw | ConvertFrom-Json } catch { $null } }
}
function Test-Alive($procId) { [bool]($procId -and (Get-Process -Id $procId -ErrorAction SilentlyContinue)) }
function Stop-AllWorkers([string]$repo) {
  foreach ($mf in @(Get-ChildItem (Join-Path $repo '.orch/logs') -Filter '*.meta.json' -ErrorAction SilentlyContinue)) {
    try {
      $m = Get-Content $mf.FullName -Raw | ConvertFrom-Json
      if (Test-Alive $m.pid) {
        if ($onWindows) { & taskkill /PID $m.pid /T /F 2>&1 | Out-Null }
        else { Stop-Process -Id $m.pid -Force -ErrorAction SilentlyContinue }
      }
    } catch { }
  }
}
function Wait-Result([string]$Repo, [string]$Id, [int]$Seconds = 90) {
  $res = Join-Path $Repo ".orch/results/$Id.md"
  $null = Wait-Until {
    if (-not (Test-Path $res)) { return $false }
    $text = Get-Content $res -Raw -ErrorAction SilentlyContinue
    [bool](($text -match '(?m)^STATUS:') -and ($text -match '(?m)^SUMMARY:'))
  } $Seconds
  Test-Path $res
}
function Get-BoardRow([string]$Repo, [string]$Id) {
  @(Get-Content (Join-Path $Repo '.orch/board.md') -ErrorAction SilentlyContinue | Where-Object { $_ -match "^\|\s*$([regex]::Escape($Id))\s*\|" })
}
function Invoke-Scenario([string]$name, [scriptblock]$body) {
  Write-Host "-- $name"
  try { & $body } catch { Assert-True $false "$name threw" "$($_.Exception.Message)`n$($_.ScriptStackTrace)" }
}
$script:Repos = New-Object System.Collections.ArrayList

try {
  # (1) B depends on A: B is queued (no worker, no result), A passes, wait releases and finishes B.
  Invoke-Scenario 'B is queued until A passes, then wait releases it' {
    Use-MockAgent
    $repo = New-TestRepo
    [void]$script:Repos.Add($repo)
    New-Brief $repo 'a' @('Goal: dependency a', 'Mock: ok', 'Scope: a.txt', 'Done-when: `exit 0`')
    New-Brief $repo 'b' @('Goal: dependent b', 'Mock: ok', 'Scope: b.txt', 'Done-when: `exit 0`', 'Depends-on: a')

    $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id b -Root $repo
    Assert-Contains $out 'QUEUED b waiting for: a' 'B is queued, not dispatched'
    $mb = Get-TestMeta $repo 'b'
    Assert-True ($null -ne $mb) 'queued meta was written'
    Assert-True ([bool]$mb.queued) 'queued meta has queued=true'
    Assert-True ($null -eq $mb.pid) 'queued meta has no pid'
    Assert-True ($null -eq $mb.conv) 'queued meta has no conv'
    Assert-True (@($mb.depends_on) -contains 'a') 'queued meta records depends_on'
    Assert-True ($mb.agent -eq 'mock') 'queued meta keeps the agent'
    Assert-True ($mb.model -eq '(agent default)') 'queued meta keeps the model'
    Assert-True ($mb.worktree -eq $false -and $mb.readonly -eq $false) 'queued meta keeps the worktree/readonly flags'
    Assert-True (-not (Test-Path (Join-Path $repo '.orch/results/b.md'))) 'no result while queued'
    Assert-True (-not (Test-Path (Join-Path $repo 'b.txt'))) 'no worker ran while queued'
    $row = @(Get-BoardRow $repo 'b')
    Assert-True ($row.Count -eq 1 -and $row[0] -match '\| queued \|') 'board shows the queued state'

    Assert-Contains (Invoke-Orch 'dispatch.ps1' -Agent mock -Id a -Root $repo) 'DISPATCHED mock a' 'A dispatched'
    Assert-True (Wait-Result $repo 'a') 'A wrote its result'

    $out = Invoke-Orch 'wait.ps1' -Ids b -Timeout 120 -Root $repo
    Assert-Contains $out '== b RELEASED (deps ok)' 'wait released B'
    Assert-True (Wait-Result $repo 'b' 10) 'B finished after release'
    Assert-Contains (Get-Content (Join-Path $repo '.orch/results/b.md') -Raw) 'STATUS: done' 'B ended done'
    Assert-True (Test-Path (Join-Path $repo 'b.txt')) 'B worker ran in its scope'
    Assert-True (Test-Path (Join-Path $repo '.orch/results/a.check')) 'the dep check was run before release'
  }

  # (2) a queued task holds no scope; the guard applies at release: wait keeps it queued (reason
  # printed once) while a conflicting task runs, then releases it once that task is gone.
  Invoke-Scenario 'scope guard applies at release, not at queue time' {
    Use-MockAgent
    $repo = New-TestRepo
    [void]$script:Repos.Add($repo)
    New-Brief $repo 'r' @('Goal: scope holder', 'Mock: hang', 'Scope: shared.txt', 'Done-when: `exit 0`')
    New-Brief $repo 'q' @('Goal: released later', 'Mock: ok', 'Scope: shared.txt', 'Done-when: `exit 0`', 'Depends-on: a')
    New-Brief $repo 'a' @('Goal: dependency a', 'Mock: ok', 'Scope: a.txt', 'Done-when: `exit 0`')

    Assert-Contains (Invoke-Orch 'dispatch.ps1' -Agent mock -Id r -Root $repo) 'DISPATCHED mock r' 'scope holder started'
    # same scope as the running task, but queueing must not be refused: a queued task holds no scope
    Assert-Contains (Invoke-Orch 'dispatch.ps1' -Agent mock -Id q -Root $repo) 'QUEUED q waiting for: a' 'queued despite the scope overlap'
    Assert-Contains (Invoke-Orch 'dispatch.ps1' -Agent mock -Id a -Root $repo) 'DISPATCHED mock a' 'dep dispatched'
    Assert-True (Wait-Result $repo 'a') 'dep wrote its result'

    $out = Invoke-Orch 'wait.ps1' -Ids q -Timeout 8 -Root $repo
    Assert-Contains $out 'STAYS QUEUED' 'a refused release stays queued'
    Assert-True (([regex]::Matches($out, 'STAYS QUEUED')).Count -eq 1) 'the refusal reason is printed once'
    $mq = Get-TestMeta $repo 'q'
    Assert-True ([bool]$mq.queued) 'still queued after the refusal'

    Assert-Contains (Invoke-Orch 'cancel.ps1' -Id r -Root $repo) 'CANCELLED' 'scope holder cancelled'
    $out = Invoke-Orch 'wait.ps1' -Ids q -Timeout 120 -Root $repo
    Assert-Contains $out '== q RELEASED (deps ok)' 'released once the conflict is gone'
    Assert-True (Wait-Result $repo 'q' 10) 'q finished after release'
  }

  # (3) C depends on a task whose check FAILs: C is blocked-dep, never runs.
  Invoke-Scenario 'a failing dep check blocks the dependent' {
    Use-MockAgent
    $repo = New-TestRepo
    [void]$script:Repos.Add($repo)
    New-Brief $repo 'd' @('Goal: failing dep', 'Mock: ok', 'Scope: d.txt', 'Done-when: `exit 1`')
    New-Brief $repo 'c' @('Goal: dependent c', 'Mock: ok', 'Scope: c.txt', 'Done-when: `exit 0`', 'Depends-on: d')

    Assert-Contains (Invoke-Orch 'dispatch.ps1' -Agent mock -Id d -Root $repo) 'DISPATCHED mock d' 'D dispatched'
    Assert-True (Wait-Result $repo 'd') 'D wrote its result'
    Assert-Contains (Invoke-Orch 'dispatch.ps1' -Agent mock -Id c -Root $repo) 'QUEUED c waiting for: d' 'C queued while D is not verified-good'

    $out = Invoke-Orch 'wait.ps1' -Ids c -Timeout 90 -Root $repo
    Assert-Contains $out 'BLOCKED-DEP' 'wait reports blocked-dep'
    $res = Get-Content (Join-Path $repo '.orch/results/c.md') -Raw
    Assert-Contains $res 'STATUS: blocked' 'C result says blocked'
    Assert-Contains $res 'SUMMARY: dependency d did not pass' 'C summary names the failed dep'
    Assert-True (-not (Test-Path (Join-Path $repo 'c.txt'))) 'C worker never ran'
    $chk = Get-Content (Join-Path $repo '.orch/results/d.check') -TotalCount 1
    Assert-True ($chk -match '^CHECK: FAIL') 'the dep check really failed'
  }

  # (4) cycles are refused, and a dep without a brief is an error (nothing is written).
  Invoke-Scenario 'a dependency cycle is refused' {
    Use-MockAgent
    $repo = New-TestRepo
    [void]$script:Repos.Add($repo)
    New-Brief $repo 'x' @('Goal: cycle x', 'Scope: x.txt', 'Done-when: `exit 0`', 'Depends-on: y')
    New-Brief $repo 'y' @('Goal: cycle y', 'Scope: y.txt', 'Done-when: `exit 0`', 'Depends-on: x')
    $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id x -Root $repo
    Assert-Contains $out 'cycle' 'the cycle is refused'
    Assert-True (-not (Test-Path (Join-Path $repo '.orch/logs/x.meta.json'))) 'no meta written for a cycle'
    Assert-True (-not (Test-Path (Join-Path $repo '.orch/results/x.md'))) 'no result written for a cycle'

    New-Brief $repo 'z' @('Goal: missing dep', 'Scope: z.txt', 'Done-when: `exit 0`', 'Depends-on: nope')
    $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id z -Root $repo
    Assert-Contains $out 'no brief' 'a dep without a brief is an error'
    Assert-True (-not (Test-Path (Join-Path $repo '.orch/logs/z.meta.json'))) 'no meta written for a missing dep'
  }

  # (5) chain A -> B -> C: one wait call releases both links and finishes all three.
  Invoke-Scenario 'a dependency chain completes with one wait call' {
    Use-MockAgent
    $repo = New-TestRepo
    [void]$script:Repos.Add($repo)
    New-Brief $repo 'l1' @('Goal: link one', 'Mock: ok', 'Scope: l1.txt', 'Done-when: `exit 0`')
    New-Brief $repo 'l2' @('Goal: link two', 'Mock: ok', 'Scope: l2.txt', 'Done-when: `exit 0`', 'Depends-on: l1')
    New-Brief $repo 'l3' @('Goal: link three', 'Mock: ok', 'Scope: l3.txt', 'Done-when: `exit 0`', 'Depends-on: l2')

    Assert-Contains (Invoke-Orch 'dispatch.ps1' -Agent mock -Id l3 -Root $repo) 'QUEUED l3 waiting for: l2' 'l3 queued'
    Assert-Contains (Invoke-Orch 'dispatch.ps1' -Agent mock -Id l2 -Root $repo) 'QUEUED l2 waiting for: l1' 'l2 queued'
    Assert-Contains (Invoke-Orch 'dispatch.ps1' -Agent mock -Id l1 -Root $repo) 'DISPATCHED mock l1' 'l1 started'

    $out = Invoke-Orch 'wait.ps1' -Timeout 240 -Root $repo
    Assert-Contains $out '== l2 RELEASED (deps ok)' 'l2 released'
    Assert-Contains $out '== l3 RELEASED (deps ok)' 'l3 released'
    Assert-True (Wait-Result $repo 'l1' 10) 'l1 done'
    Assert-True (Wait-Result $repo 'l2' 10) 'l2 done'
    Assert-True (Wait-Result $repo 'l3' 10) 'l3 done'
    Assert-True (Test-Path (Join-Path $repo 'l3.txt')) 'l3 worker ran in its scope'
    $checks = Invoke-Orch 'wait.ps1' -Ids 'l1,l2,l3' -Timeout 0 -Root $repo
    Assert-NotContains $checks 'CHECK: FAIL' 'every chain check passes'
  }
} finally {
  foreach ($r in $script:Repos) { Stop-AllWorkers $r }
  Remove-TestRepos
}
Complete-Test 'deps (queue, release, blocked-dep, cycle, chain)'
