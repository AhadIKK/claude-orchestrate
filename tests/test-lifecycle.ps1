# Lifecycle tests with the mock worker: cancel, model fallback, dead-worker retry, worktree + integrate,
# integrate safety (running task refused, discard, failing pre-commit hook). One throwaway repo per scenario.
# Runs on Windows PowerShell 5.1 and PowerShell 7.  Usage: pwsh -NoProfile -File tests/test-lifecycle.ps1
. "$PSScriptRoot/_lib/harness.ps1"
$onWindows = ($env:OS -eq 'Windows_NT')

function Get-TestMeta([string]$repo, [string]$id) {
  $f = Join-Path $repo ".orch/logs/$id.meta.json"
  if (Test-Path $f) { try { Get-Content $f -Raw | ConvertFrom-Json } catch { $null } }
}
function Test-Alive($procId) { [bool]($procId -and (Get-Process -Id $procId -ErrorAction SilentlyContinue)) }
# Worker logs can mix UTF-16 (5.1 redirection) and UTF-8 (Add-Content) segments: drop NULs, decode as UTF-8.
function Read-LogText([string]$path) {
  if (-not (Test-Path $path)) { return '' }
  $bytes = @([IO.File]::ReadAllBytes($path) | Where-Object { $_ -ne 0 })
  [Text.Encoding]::UTF8.GetString([byte[]]$bytes)
}
# The result file appears just before the worker exits; integrate must not race a process whose cwd is the worktree.
function Wait-WorkerExit([string]$repo, [string]$id) {
  $m = Get-TestMeta $repo $id
  [void](Wait-Until { -not (Test-Alive $m.pid) -and -not (Get-MockProcs $id) } 30)
}
# Mock worker processes for a task (Windows only: needs the command line).
function Get-MockProcs([string]$id) {
  if (-not $onWindows) { return @() }
  @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -and $_.CommandLine -like '*mock-worker.ps1*' -and $_.CommandLine -like "*tasks/$id.md*" })
}
# Merge commits in the test repos need an identity even where no global git identity exists (CI).
function New-LifeRepo {
  $r = New-TestRepo
  Invoke-TestGit $r config user.name test | Out-Null
  Invoke-TestGit $r config user.email test@example.invalid | Out-Null
  [void]$script:Repos.Add($r)
  $r
}
function Invoke-Scenario([string]$name, [scriptblock]$body) {
  Write-Host "-- $name"
  try { & $body } catch { Assert-True $false "$name threw" "$($_.Exception.Message)`n$($_.ScriptStackTrace)" }
}
$script:Repos = New-Object System.Collections.ArrayList

try {
  # (1) hang -> cancel kills the worker tree, wait shows CANCELLED, scope is free again
  Invoke-Scenario 'cancel a hanging worker' {
    Use-MockAgent
    $repo = New-LifeRepo
    New-Brief $repo 'c1' @('Mock: hang', 'Scope: a.txt')
    $out = Invoke-Orch dispatch.ps1 -Agent mock -Id c1 -Root $repo
    Assert-Contains $out 'DISPATCHED mock c1' 'hang task dispatched'
    $meta = Get-TestMeta $repo 'c1'
    $workerPid = $meta.pid
    Assert-True (Test-Alive $workerPid) 'worker process is alive after dispatch' "(pid $workerPid)"
    $mocks = @()
    if ($onWindows) {
      $mocks = @(Wait-Until { Get-MockProcs 'c1' } 30)
      Assert-True ($mocks.Count -gt 0) 'mock child process started'
    }
    New-Brief $repo 'c1b' @('Mock: ok', 'Scope: a.txt')
    $out = Invoke-Orch dispatch.ps1 -Agent mock -Id c1b -Root $repo
    Assert-Contains $out 'Scope conflict' 'overlapping dispatch refused while c1 runs'

    $out = Invoke-Orch cancel.ps1 -Id c1 -Root $repo
    Assert-Contains $out 'CANCELLED c1' 'cancel reports CANCELLED'
    Assert-True (-not (Test-Alive $workerPid)) 'worker process (meta pid) is gone after cancel'
    foreach ($m in $mocks) { Assert-True (-not (Test-Alive $m.ProcessId)) "mock child $($m.ProcessId) killed with the tree" }
    $out = Invoke-Orch wait.ps1 -Ids c1 -Timeout 0 -Root $repo
    Assert-Contains $out 'CANCELLED' 'wait shows CANCELLED'

    $out = Invoke-Orch dispatch.ps1 -Agent mock -Id c1b -Root $repo
    Assert-Contains $out 'DISPATCHED mock c1b' 'new dispatch onto the same scope accepted after cancel'
    $out = Invoke-Orch wait.ps1 -Ids c1b -Timeout 60 -Root $repo
    Assert-Contains $out '== c1b [mock' 'follow-up task finished'
    Assert-Contains $out 'DONE' 'follow-up task DONE'
  }

  # (2) bad model with a fallback -> fallback used, task DONE
  Invoke-Scenario 'fallback model' {
    Use-MockAgent -Model bad -Fallback good
    $repo = New-LifeRepo
    New-Brief $repo 'f1' @('Mock: ok', 'Scope: a.txt')
    $out = Invoke-Orch dispatch.ps1 -Agent mock -Id f1 -Root $repo
    Assert-Contains $out 'fallback=good' 'dispatch announces the fallback model'
    $out = Invoke-Orch wait.ps1 -Ids f1 -Timeout 90 -Root $repo
    Assert-Contains $out 'DONE' 'task with fallback ends DONE'
    Wait-WorkerExit $repo 'f1'
    $log = Read-LogText (Join-Path $repo '.orch/logs/f1.log')
    Assert-Contains $log 'retrying on good' 'log mentions retrying on the fallback model'
    Assert-Contains $log 'model=good' 'mock ran with the fallback model'
    Assert-True (Test-Path (Join-Path $repo 'a.txt')) 'fallback run wrote the scope file'
  }

  # (3) bad model, no fallback -> DEAD, retried once, then DEAD with no result
  Invoke-Scenario 'dead worker retry' {
    Use-MockAgent -Model bad -Settings @{ max_retries = 1; dead_minutes = 1 }
    $repo = New-LifeRepo
    New-Brief $repo 'd1' @('Mock: ok', 'Scope: a.txt')
    $out = Invoke-Orch dispatch.ps1 -Agent mock -Id d1 -Root $repo
    Assert-Contains $out 'DISPATCHED mock d1' 'dead-path task dispatched'
    $out = Invoke-Orch wait.ps1 -Ids d1 -Timeout 120 -Root $repo
    Assert-Contains $out 'DEAD (idle' 'wait reports the first DEAD'
    Assert-Contains $out '-> retry 1/1' 'wait re-dispatches once'
    Assert-Contains $out 'DISPATCHED mock d1' 'retry dispatch printed'
    Assert-Contains $out 'DEAD (no result' 'wait finally reports DEAD with no result'
    $iRetry = $out.IndexOf('-> retry 1/1'); $iFinal = $out.IndexOf('DEAD (no result')
    Assert-True ($iRetry -ge 0 -and $iFinal -gt $iRetry) 'final DEAD comes after the retry'
    Assert-True (-not (Test-Path (Join-Path $repo '.orch/results/d1.md'))) 'no result file for the dead task'
    Assert-True ([int](Get-TestMeta $repo 'd1').retries -eq 1) 'meta records one retry'
  }

  # (4) worktree + ok -> SCOPE ok in worktree, integrate merges, worktree removed
  Invoke-Scenario 'worktree integrate' {
    Use-MockAgent
    $repo = New-LifeRepo
    New-Brief $repo 'w1' @('Mock: ok', 'Mock-Content: from-w1', 'Scope: a.txt')
    $out = Invoke-Orch dispatch.ps1 -Agent mock -Id w1 -Root $repo -Worktree
    Assert-Contains $out 'worktree=' 'worktree dispatch'
    $wt = (Get-TestMeta $repo 'w1').workdir
    $out = Invoke-Orch wait.ps1 -Ids w1 -Timeout 60 -Root $repo
    Assert-Contains $out 'DONE' 'worktree task DONE'
    Assert-Contains $out 'SCOPE: ok' 'SCOPE ok'
    Assert-Contains $out 'in worktree' 'SCOPE audited in the worktree'
    Assert-True (-not (Test-Path (Join-Path $repo 'a.txt'))) 'main tree untouched before integrate'
    Wait-WorkerExit $repo 'w1'
    $out = Invoke-Orch integrate.ps1 -Id w1 -Root $repo
    Assert-Contains $out 'MERGED orch/w1' 'integrate merges'
    $f = Join-Path $repo 'a.txt'
    Assert-True ((Test-Path $f) -and ((Get-Content $f -Raw) -match 'from-w1')) 'merged file is in the main tree'
    Assert-True (-not (Test-Path $wt)) 'worktree folder removed' "($wt)"
  }

  # (5) worktree + worker commit -> SCOPE ok, integrate merges the committed change
  Invoke-Scenario 'worktree with worker commit' {
    Use-MockAgent
    $repo = New-LifeRepo
    New-Brief $repo 'w2' @('Mock: commit', 'Mock-Content: from-w2', 'Scope: a.txt')
    $out = Invoke-Orch dispatch.ps1 -Agent mock -Id w2 -Root $repo -Worktree
    $wt = (Get-TestMeta $repo 'w2').workdir
    $out = Invoke-Orch wait.ps1 -Ids w2 -Timeout 60 -Root $repo
    Assert-Contains $out 'DONE' 'committing worktree task DONE'
    Assert-Contains $out 'SCOPE: ok (1 changed file(s) in worktree)' 'committed in-scope change audited as ok'
    $log = @(Invoke-TestGit $repo log --format=%s orch/w2) -join "`n"
    Assert-Contains $log 'mock commit w2' 'worker commit is on the branch'
    Wait-WorkerExit $repo 'w2'
    $out = Invoke-Orch integrate.ps1 -Id w2 -Root $repo
    Assert-Contains $out 'MERGED orch/w2' 'integrate merges the committed change'
    $f = Join-Path $repo 'a.txt'
    Assert-True ((Test-Path $f) -and ((Get-Content $f -Raw) -match 'from-w2')) 'committed file is in the main tree'
    Assert-True (-not (Test-Path $wt)) 'worktree folder removed'
  }

  # (6) integrate refuses a running worktree task; cancel + -Discard removes worktree and branch
  Invoke-Scenario 'integrate refuses running task, discard' {
    Use-MockAgent
    $repo = New-LifeRepo
    New-Brief $repo 'w3' @('Mock: hang', 'Scope: a.txt')
    $out = Invoke-Orch dispatch.ps1 -Agent mock -Id w3 -Root $repo -Worktree
    $meta = Get-TestMeta $repo 'w3'; $wt = $meta.workdir
    Assert-True (Test-Path $wt) 'worktree created'
    $out = Invoke-Orch integrate.ps1 -Id w3 -Root $repo
    Assert-Contains $out 'still running' 'integrate refused while the worker runs'
    Assert-NotContains $out 'MERGED' 'nothing merged while running'
    Assert-True (Test-Path $wt) 'worktree kept after refusal'
    $out = Invoke-Orch cancel.ps1 -Id w3 -Root $repo
    Assert-Contains $out 'CANCELLED w3' 'worktree task cancelled'
    Assert-Contains $out 'worktree kept' 'cancel keeps the worktree'
    Assert-True (-not (Test-Alive $meta.pid)) 'worker gone after cancel'
    Wait-WorkerExit $repo 'w3'
    $out = Invoke-Orch integrate.ps1 -Id w3 -Root $repo -Discard
    Assert-Contains $out 'DISCARDED w3' 'discard reported'
    Assert-True (-not (Test-Path $wt)) 'worktree folder removed by discard' "($wt)"
    $br = @(Invoke-TestGit $repo branch --list 'orch/w3') -join ''
    Assert-True (-not $br.Trim()) 'branch orch/w3 removed by discard' "(got: $br)"
  }

  # (7) failing pre-commit hook -> integrate keeps the worktree; without the hook it merges
  Invoke-Scenario 'pre-commit hook failure keeps worktree' {
    Use-MockAgent
    $repo = New-LifeRepo
    New-Brief $repo 'w4' @('Mock: ok', 'Mock-Content: from-w4', 'Scope: a.txt')
    $out = Invoke-Orch dispatch.ps1 -Agent mock -Id w4 -Root $repo -Worktree
    $wt = (Get-TestMeta $repo 'w4').workdir
    $out = Invoke-Orch wait.ps1 -Ids w4 -Timeout 60 -Root $repo
    Assert-Contains $out 'DONE' 'hook-scenario task DONE'
    Wait-WorkerExit $repo 'w4'
    $hook = Join-Path $repo '.git/hooks/pre-commit'
    New-Item -ItemType Directory -Force (Split-Path $hook -Parent) | Out-Null
    [IO.File]::WriteAllText($hook, "#!/bin/sh`necho 'pre-commit: refused by test' >&2`nexit 1`n")
    if (-not $onWindows) { & chmod +x $hook }
    $out = Invoke-Orch integrate.ps1 -Id w4 -Root $repo
    Assert-Contains $out 'FAILED to commit' 'integrate reports the refused commit'
    Assert-NotContains $out 'MERGED' 'nothing merged while the hook refuses'
    Assert-True (Test-Path (Join-Path $wt 'a.txt')) 'worktree and its work kept'
    Assert-True (-not (Test-Path (Join-Path $repo 'a.txt'))) 'main tree unchanged'
    Remove-Item $hook -Force
    $out = Invoke-Orch integrate.ps1 -Id w4 -Root $repo
    Assert-Contains $out 'MERGED orch/w4' 'integrate merges once the hook is gone'
    $f = Join-Path $repo 'a.txt'
    Assert-True ((Test-Path $f) -and ((Get-Content $f -Raw) -match 'from-w4')) 'file merged into the main tree'
    Assert-True (-not (Test-Path $wt)) 'worktree removed after merge'
  }
} finally {
  # stop any worker still alive (failed assertions can leave hang tasks behind)
  foreach ($r in $script:Repos) {
    foreach ($mf in @(Get-ChildItem (Join-Path $r '.orch/logs') -Filter '*.meta.json' -ErrorAction SilentlyContinue)) {
      try {
        $m = Get-Content $mf.FullName -Raw | ConvertFrom-Json
        if (Test-Alive $m.pid) {
          if ($onWindows) { & taskkill /PID $m.pid /T /F 2>&1 | Out-Null } else { Stop-Process -Id $m.pid -Force -ErrorAction SilentlyContinue }
        }
        foreach ($p in (Get-MockProcs $m.id)) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
      } catch { }
    }
  }
  Remove-TestRepos
}
Complete-Test 'lifecycle (cancel, fallback, retry, worktree, integrate)'
