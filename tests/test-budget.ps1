# Budget tests with the mock worker: a task over its time budget is cancelled by wait, a task under budget is
# left alone, and with budget_action=downgrade the task is re-dispatched once with the cheap model and then
# cancelled. The start time is backdated so the suite stays fast; the real elapsed check is the same code path.
# Runs on Windows PowerShell 5.1 and PowerShell 7.  Usage: pwsh -NoProfile -File tests/test-budget.ps1
. "$PSScriptRoot/_lib/harness.ps1"
$onWindows = ($env:OS -eq 'Windows_NT')

function Get-TestMeta([string]$repo, [string]$id) {
  $f = Join-Path $repo ".orch/logs/$id.meta.json"
  if (Test-Path $f) { try { Get-Content $f -Raw | ConvertFrom-Json } catch { $null } }
}
function Set-TestStarted([string]$repo, [string]$id, [int]$minutesAgo) {
  $f = Join-Path $repo ".orch/logs/$id.meta.json"
  $m = Get-Content $f -Raw | ConvertFrom-Json
  $m.started = (Get-Date).AddMinutes(-$minutesAgo).ToString('o')
  $m | ConvertTo-Json -Depth 8 | Set-Content $f -Encoding utf8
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
function Invoke-Scenario([string]$name, [scriptblock]$body) {
  Write-Host "-- $name"
  try { & $body } catch { Assert-True $false "$name threw" "$($_.Exception.Message)`n$($_.ScriptStackTrace)" }
}
$script:Repos = New-Object System.Collections.ArrayList

try {
  # (1) "Budget: 1m" + a start 5 minutes ago -> wait cancels the hanging worker (default action).
  Invoke-Scenario 'time budget cancels the worker' {
    Use-MockAgent
    $repo = New-TestRepo
    [void]$script:Repos.Add($repo)
    New-Brief $repo 'b1' @('Goal: budget cancel', 'Mock: hang', 'Budget: 1m', 'Scope: a.txt', 'Done-when: `exit 0`')
    $out = Invoke-Orch dispatch.ps1 -Agent mock -Id b1 -Root $repo
    Assert-Contains $out 'DISPATCHED mock b1' 'hang task dispatched'
    Set-TestStarted $repo 'b1' 5
    $out = Invoke-Orch wait.ps1 -Ids b1 -Timeout 120 -Root $repo
    Assert-Contains $out 'OVER BUDGET' 'wait reports OVER BUDGET'
    Assert-Contains $out '-> cancel' 'default budget_action cancels'
    Assert-Contains $out 'CANCELLED' 'the cancelled result is shown'
    Assert-True (Test-Path (Join-Path $repo '.orch/logs/b1.cancelled')) 'cancel marker written'
    Assert-True (-not (Test-Alive (Get-TestMeta $repo 'b1').pid)) 'worker process stopped'
    $res = Get-Content (Join-Path $repo '.orch/results/b1.md') -Raw
    Assert-Contains $res 'STATUS: cancelled' 'result records cancelled'
  }

  # (2) "Budget: 5m" and only a few seconds elapsed -> wait must not touch the task.
  Invoke-Scenario 'task under budget is untouched' {
    Use-MockAgent
    $repo = New-TestRepo
    [void]$script:Repos.Add($repo)
    New-Brief $repo 'b2' @('Goal: budget under', 'Mock: hang', 'Budget: 5m', 'Scope: a.txt', 'Done-when: `exit 0`')
    $out = Invoke-Orch dispatch.ps1 -Agent mock -Id b2 -Root $repo
    Assert-Contains $out 'DISPATCHED mock b2' 'under-budget task dispatched'
    $out = Invoke-Orch wait.ps1 -Ids b2 -Timeout 8 -Root $repo
    Assert-NotContains $out 'OVER BUDGET' 'under-budget task is not reported'
    Assert-True (-not (Test-Path (Join-Path $repo '.orch/logs/b2.cancelled'))) 'no cancel marker'
    Assert-True (Test-Alive (Get-TestMeta $repo 'b2').pid) 'worker still running'
  }

  # (3) token budget: a worker log with 1.2k tokens crosses "Budget: 1k" (no dispatch needed).
  Invoke-Scenario 'token budget cancels the worker' {
    Use-MockAgent
    $repo = New-TestRepo
    [void]$script:Repos.Add($repo)
    New-Brief $repo 't1' @('Goal: token budget', 'Budget: 1k', 'Scope: a.txt', 'Done-when: `exit 0`')
    New-Item -ItemType Directory -Force (Join-Path $repo '.orch/logs') | Out-Null
    $step = '{"type":"step_finish","part":{"tokens":{"input":800,"output":400,"reasoning":0,"cache":{"read":0,"write":0}},"cost":0.01}}'
    Set-Content (Join-Path $repo '.orch/logs/t1.log') $step -Encoding utf8
    $meta = @{ id = 't1'; agent = 'mock'; model = 'mock'; started = (Get-Date).ToString('o')
      pid = $null; conv = $null; retries = 0; worktree = $false; readonly = $false } | ConvertTo-Json
    Set-Content (Join-Path $repo '.orch/logs/t1.meta.json') $meta -Encoding utf8
    $out = Invoke-Orch wait.ps1 -Ids t1 -Timeout 30 -Root $repo
    Assert-Contains $out 'OVER BUDGET (tokens' 'wait reports the token budget'
    Assert-Contains $out '-> cancel' 'token budget is cancelled'
    Assert-True (Test-Path (Join-Path $repo '.orch/logs/t1.cancelled')) 'token budget cancel marker written'
  }

  # (4) no Budget line -> budget_minutes from config applies.
  Invoke-Scenario 'config default budget' {
    Use-MockAgent -Settings @{ budget_minutes = 1 }
    $repo = New-TestRepo
    [void]$script:Repos.Add($repo)
    New-Brief $repo 't2' @('Goal: config budget', 'Scope: a.txt', 'Done-when: `exit 0`')
    New-Item -ItemType Directory -Force (Join-Path $repo '.orch/logs') | Out-Null
    Set-Content (Join-Path $repo '.orch/logs/t2.log') 'starting' -Encoding utf8
    $meta = @{ id = 't2'; agent = 'mock'; model = 'mock'; started = (Get-Date).AddMinutes(-5).ToString('o')
      pid = $null; conv = $null; retries = 0; worktree = $false; readonly = $false } | ConvertTo-Json
    Set-Content (Join-Path $repo '.orch/logs/t2.meta.json') $meta -Encoding utf8
    $out = Invoke-Orch wait.ps1 -Ids t2 -Timeout 30 -Root $repo
    Assert-Contains $out 'OVER BUDGET' 'config budget_minutes is used when the brief has no Budget line'
    Assert-Contains $out '-> cancel' 'config budget cancels'
  }

  # (5) budget_action=downgrade -> cancel, re-dispatch with the cheap model once, then cancel that run.
  Invoke-Scenario 'downgrade re-dispatches once, then cancels' {
    Use-MockAgent -Model expensive -Settings @{ budget_action = 'downgrade' }
    $repo = New-TestRepo
    [void]$script:Repos.Add($repo)
    $cfgFile = $env:ORCH_USER_CONFIG   # give the mock a distinct cheap model (Use-MockAgent uses Model for both)
    $j = Get-Content $cfgFile -Raw | ConvertFrom-Json
    $j.agents.mock.model_cheap = 'cheap-model'
    $j | ConvertTo-Json -Depth 6 | Set-Content $cfgFile -Encoding utf8
    New-Brief $repo 'b3' @('Goal: budget downgrade', 'Mock: hang', 'Budget: 1m', 'Scope: a.txt', 'Done-when: `exit 0`')
    $out = Invoke-Orch dispatch.ps1 -Agent mock -Id b3 -Model expensive -Root $repo
    Assert-Contains $out 'DISPATCHED mock b3 expensive' 'task dispatched with the expensive model'
    Set-TestStarted $repo 'b3' 5
    $out = Invoke-Orch wait.ps1 -Ids b3 -Timeout 150 -Root $repo
    Assert-Contains $out 'OVER BUDGET' 'wait reports OVER BUDGET'
    Assert-Contains $out '-> downgrade' 'the first over-budget pass downgrades'
    Assert-Contains $out '-> cancel' 'the downgraded run is cancelled when it passes the budget again'
    Assert-True (([regex]::Matches($out, '-> downgrade')).Count -eq 1) 'downgraded exactly once'
    Assert-True (([regex]::Matches($out, 'DISPATCHED mock b3')).Count -eq 1) 're-dispatched exactly once'
    $m = Get-TestMeta $repo 'b3'
    Assert-True ($m.model -eq 'cheap-model') 're-dispatched with the cheap model' "(got: $($m.model))"
    Assert-True ([bool]$m.downgraded) 'new meta records downgraded=true'
    $log = Get-Content (Join-Path $repo '.orch/logs/b3.log') -Raw -ErrorAction SilentlyContinue
    Assert-Contains $log 'model=cheap-model' 'the cheap model actually ran'
    $res = Get-Content (Join-Path $repo '.orch/results/b3.md') -Raw
    Assert-Contains $res 'STATUS: cancelled' 'downgraded task ends cancelled'
    Assert-True (Test-Path (Join-Path $repo '.orch/logs/b3.cancelled')) 'cancel marker written'
  }
} finally {
  foreach ($r in $script:Repos) { Stop-AllWorkers $r }
  Remove-TestRepos
}
Complete-Test 'budget (cancel, untouched, tokens, config, downgrade)'
