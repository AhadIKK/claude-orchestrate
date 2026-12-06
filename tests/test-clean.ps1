# clean.ps1 with the mock worker: a finished task is archived, a running (Mock: hang) task and an
# unintegrated worktree task are kept, -WhatIf and -Days move nothing, HANDOFF.md/board.md/events.jsonl stay,
# the archived id leaves the port registry. Runs on Windows PowerShell 5.1 and PowerShell 7.
# Usage: pwsh -NoProfile -File tests/test-clean.ps1
. "$PSScriptRoot/_lib/harness.ps1"

function Get-TestMeta([string]$repo, [string]$id) {
  $f = Join-Path $repo ".orch/logs/$id.meta.json"
  if (Test-Path $f) { try { Get-Content $f -Raw | ConvertFrom-Json } catch { $null } }
}
function Test-Alive($procId) { [bool]($procId -and (Get-Process -Id $procId -ErrorAction SilentlyContinue)) }
function Wait-Finished([string]$repo, [string]$id) {
  $res = Join-Path $repo ".orch/results/$id.md"
  [void](Wait-Until { (Test-Path $res) -and ((Get-Content $res -Raw) -match '(?m)^SUMMARY:') } 60)
  $m = Get-TestMeta $repo $id
  [void](Wait-Until { -not (Test-Alive $m.pid) } 30)   # the result appears just before the worker exits
  Test-Path $res
}
function Get-Archives([string]$repo) { @(Get-ChildItem (Join-Path $repo '.orch/archive') -Directory -ErrorAction SilentlyContinue) }

$repo = $null
try {
  Use-MockAgent
  $repo = New-TestRepo
  Invoke-TestGit $repo config user.name test | Out-Null
  Invoke-TestGit $repo config user.email test@example.invalid | Out-Null
  $orch = Join-Path $repo '.orch'

  New-Brief $repo 'cdone' @('Mock: ok', 'Scope: done.txt')
  New-Brief $repo 'cwt' @('Mock: ok', 'Scope: wt.txt')
  New-Brief $repo 'chang' @('Mock: hang', 'Scope: hang.txt')
  New-Brief $repo 'cdoneb' @('Mock: ok', 'Scope: doneb.txt')   # "cdone" is a prefix of this id: each task must move only its own files
  Assert-Contains (Invoke-Orch dispatch.ps1 -Agent mock -Id cdone -Root $repo) 'DISPATCHED mock cdone' 'finished task dispatched'
  Assert-Contains (Invoke-Orch dispatch.ps1 -Agent mock -Id cdoneb -Root $repo) 'DISPATCHED mock cdoneb' 'second finished task dispatched'
  Assert-Contains (Invoke-Orch dispatch.ps1 -Agent mock -Id cwt -Root $repo -Worktree) 'DISPATCHED mock cwt' 'worktree task dispatched'
  Assert-Contains (Invoke-Orch dispatch.ps1 -Agent mock -Id chang -Root $repo) 'DISPATCHED mock chang' 'hang task dispatched'
  $script:HangPid = (Get-TestMeta $repo 'chang').pid
  Assert-True (Wait-Finished $repo 'cdone') 'cdone finished'
  Assert-True (Wait-Finished $repo 'cdoneb') 'cdoneb finished'
  Assert-True (Wait-Finished $repo 'cwt') 'cwt finished'
  New-Item -ItemType Directory -Force (Join-Path $orch 'tmp/cdone') | Out-Null
  Set-Content (Join-Path $orch 'tmp/cdone/scratch.txt') 'x' -Encoding ascii
  $keepFiles = 'HANDOFF.md', 'board.md', 'messages.md', 'events.jsonl', 'logs/ports.lock'
  foreach ($f in $keepFiles) { Assert-True (Test-Path (Join-Path $orch $f)) "$f exists before clean" }
  $before = @{}; foreach ($f in $keepFiles) { $before[$f] = Get-Content (Join-Path $orch $f) -Raw }

  # -WhatIf: reports, moves nothing
  $out = Invoke-Orch clean.ps1 -Root $repo -WhatIf
  Assert-Contains $out 'would archive cdone' '-WhatIf names the finished task'
  Assert-Contains $out 'keep chang: running' '-WhatIf keeps the running task'
  Assert-Contains $out 'keep cwt: worktree not integrated' '-WhatIf keeps the unintegrated worktree task'
  Assert-True ((Get-Archives $repo).Count -eq 0) '-WhatIf created no archive'
  Assert-True (Test-Path (Join-Path $orch 'tasks/cdone.md')) '-WhatIf left the brief'
  Assert-True (Test-Path (Join-Path $orch 'results/cdone.md')) '-WhatIf left the result'

  # -Days 5: everything is fresh, nothing moves
  $out = Invoke-Orch clean.ps1 -Root $repo -Days 5
  Assert-Contains $out 'keep cdone: done, newer than 5 day(s)' '-Days keeps a fresh finished task'
  Assert-True ((Get-Archives $repo).Count -eq 0) '-Days 5 created no archive'

  # real run
  $out = Invoke-Orch clean.ps1 -Root $repo
  Assert-Contains $out 'archived cdone (done)' 'finished task archived'
  Assert-Contains $out 'archived cdoneb (done)' 'second finished task archived'
  Assert-Contains $out 'keep chang: running' 'running task kept'
  Assert-Contains $out 'keep cwt: worktree not integrated' 'unintegrated worktree task kept'
  Assert-Contains $out 'TOTAL: archived 2, kept 2' 'total line'
  $arch = @(Get-Archives $repo)
  Assert-True ($arch.Count -eq 1) 'one archive folder created'
  if ($arch.Count) {
    $a = $arch[0].FullName
    Assert-True ($arch[0].Name -match '^\d{4}-\d{4}-\d{4}$') "archive folder named yyyy-MMdd-HHmm ($($arch[0].Name))"
    foreach ($p in 'tasks/cdone.md', 'results/cdone.md', 'logs/cdone.meta.json', 'logs/cdone.log', 'tmp/cdone/scratch.txt', 'tasks/cdoneb.md', 'results/cdoneb.md') {
      Assert-True (Test-Path (Join-Path $a $p)) "archive holds $p"
    }
  }
  foreach ($p in 'tasks/cdone.md', 'results/cdone.md', 'logs/cdone.meta.json', 'tmp/cdone') { Assert-True (-not (Test-Path (Join-Path $orch $p))) "$p moved out of .orch" }
  foreach ($p in 'tasks/chang.md', 'logs/chang.meta.json', 'tasks/cwt.md', 'results/cwt.md', 'logs/cwt.meta.json') { Assert-True (Test-Path (Join-Path $orch $p)) "$p kept" }
  foreach ($f in 'HANDOFF.md', 'board.md', 'messages.md', 'events.jsonl') {
    Assert-True ((Test-Path (Join-Path $orch $f)) -and ((Get-Content (Join-Path $orch $f) -Raw) -eq $before[$f])) "$f untouched"
  }
  $reg = Get-Content (Join-Path $orch 'logs/ports.lock') -Raw | ConvertFrom-Json
  $names = @($reg.PSObject.Properties.Name)
  Assert-True (($names -notcontains 'cdone') -and ($names -notcontains 'cdoneb')) "archived ids left the port registry ($($names -join ','))"
  Assert-True (($names -contains 'chang') -and ($names -contains 'cwt')) 'kept ids stay in the port registry'
  Assert-True ((Get-Content (Join-Path $orch 'tasks/chang.md') -Raw) -match 'Mock: hang') 'running brief intact'

  # registry busy: archived anyway, registry left alone
  Assert-Contains (Invoke-Orch cancel.ps1 -Id chang -Root $repo) 'CANCELLED chang' 'hang task cancelled'
  $lock = [IO.File]::Open((Join-Path $orch 'logs/ports.lock'), [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
  try { $out = Invoke-Orch clean.ps1 -Root $repo } finally { $lock.Dispose() }
  Assert-Contains $out 'archived chang (cancelled)' 'cancelled task archived on the next run'
  Assert-Contains $out 'port registry busy' 'busy registry reported'
  Assert-True ((@((Get-Content (Join-Path $orch 'logs/ports.lock') -Raw | ConvertFrom-Json).PSObject.Properties.Name)) -contains 'chang') 'busy registry not modified'
  Assert-True ((Get-Archives $repo).Count -eq 2) 'second run in the same minute gets its own archive folder'

  # after integrate the worktree task is archived too
  $null = Invoke-Orch verify.ps1 -Id cwt -Root $repo   # integrate only takes verified work
Assert-Contains (Invoke-Orch integrate.ps1 -Id cwt -Root $repo) 'MERGED orch/cwt' 'worktree task integrated'
  $out = Invoke-Orch clean.ps1 -Root $repo
  Assert-Contains $out 'archived cwt (done)' 'integrated worktree task archived'
} catch {
  Assert-True $false 'test threw' "$($_.Exception.Message)`n$($_.ScriptStackTrace)"
} finally {
  if ($repo) {
    if (Test-Alive $script:HangPid) {
      if ($env:OS -eq 'Windows_NT') { taskkill /PID $script:HangPid /T /F 2>&1 | Out-Null } else { Stop-Process -Id $script:HangPid -Force -ErrorAction SilentlyContinue }
    }
  }
  Remove-TestRepos
}

Complete-Test 'clean archives finished tasks and keeps running/unintegrated ones'
