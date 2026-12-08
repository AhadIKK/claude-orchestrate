# Regression test for lib.ps1: partial results in Get-TaskState, NUL-delimited non-ASCII and rename
# handling in Get-ChangedFiles, BaseSha committed diffs, and ChangedFilesError on git failures.
# Runs on Windows PowerShell 5.1 and pwsh 7.
# never write into the real history or project registry, even when run on its own
if (-not $env:ORCH_HISTORY) { $env:ORCH_HISTORY = Join-Path ([IO.Path]::GetTempPath()) ('orch-history-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.jsonl') }
if (-not $env:ORCH_PROJECTS) { $env:ORCH_PROJECTS = Join-Path ([IO.Path]::GetTempPath()) ('orch-projects-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt') }
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
. (Join-Path $repoRoot 'skills/orchestrate/scripts/lib.ps1')

$failures = New-Object System.Collections.ArrayList
function Assert-True([bool]$cond, [string]$what) {
  if (-not $cond) {
    Write-Host "FAIL: $what" -ForegroundColor Red
    [void]$failures.Add($what)
  }
}

$cfg = Get-OrchConfig
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('orch-lib-g2-' + [guid]::NewGuid().ToString('N'))
try {
  New-Item -ItemType Directory -Force $tmp | Out-Null

  # --- 1. Get-TaskState: partial vs complete result files ---
  $orch = Join-Path $tmp 'orch-state/.orch'
  foreach ($d in 'tasks', 'results', 'logs') { New-Item -ItemType Directory -Force (Join-Path $orch $d) | Out-Null }
  Set-Content (Join-Path $orch 'tasks/t1.md') '# t1' -Encoding utf8
  $res1 = Join-Path $orch 'results/t1.md'

  # STATUS only, no meta -> pending (not done)
  Set-Content $res1 'STATUS: done' -Encoding utf8
  $s = Get-TaskState $orch 't1' $cfg
  Assert-True ($s.State -eq 'pending') "STATUS-only without meta should be 'pending', got '$($s.State)'"

  # STATUS only, live pid -> running (not done)
  $meta = @{ id = 't1'; agent = 'test'; model = 'm'; started = (Get-Date).ToString('o'); pid = $PID } | ConvertTo-Json
  Set-Content (Join-Path $orch 'logs/t1.meta.json') $meta -Encoding utf8
  $s = Get-TaskState $orch 't1' $cfg
  Assert-True ($s.State -eq 'running') "STATUS-only with live pid should be 'running', got '$($s.State)'"

  # SUMMARY only, live pid -> running (not done)
  Set-Content $res1 'SUMMARY: still writing' -Encoding utf8
  $s = Get-TaskState $orch 't1' $cfg
  Assert-True ($s.State -eq 'running') "SUMMARY-only with live pid should be 'running', got '$($s.State)'"

  # Both STATUS and SUMMARY -> done
  Set-Content $res1 @('STATUS: done', 'SUMMARY: finished cleanly') -Encoding utf8
  $s = Get-TaskState $orch 't1' $cfg
  Assert-True ($s.State -eq 'done') "STATUS + SUMMARY should be 'done', got '$($s.State)'"

  # Both STATUS: blocked and SUMMARY -> blocked
  Set-Content $res1 @('STATUS: blocked', 'SUMMARY: need permission') -Encoding utf8
  $s = Get-TaskState $orch 't1' $cfg
  Assert-True ($s.State -eq 'blocked') "STATUS: blocked + SUMMARY should be 'blocked', got '$($s.State)'"

  # --- 2. Get-ChangedFiles: non-ASCII, renames, ignore rules, BaseSha ---
  $gitRepo = Join-Path $tmp 'repo'
  New-Item -ItemType Directory -Force $gitRepo | Out-Null
  $null = git -C $gitRepo init -q
  $null = git -C $gitRepo config user.email 'test@example.com'
  $null = git -C $gitRepo config user.name 'Test User'

  $since = (Get-Date).AddMinutes(-5)
  Set-Content (Join-Path $gitRepo 'base.txt') 'v1' -Encoding utf8
  Set-Content (Join-Path $gitRepo 'rename-src.txt') 'unique content for rename detection 1234567890' -Encoding utf8
  $null = git -C $gitRepo add -A
  $null = git -C $gitRepo commit -q -m 'initial'
  $baseSha = (git -C $gitRepo rev-parse HEAD | Select-Object -First 1).Trim()

  # Committed changes after BaseSha (including non-ASCII and an ignored path)
  $committedNonAscii = 'comm-' + [char]0x00E9 + '.txt'
  Set-Content (Join-Path $gitRepo 'committed-after.txt') 'committed' -Encoding utf8
  Set-Content (Join-Path $gitRepo $committedNonAscii) 'committed utf8' -Encoding utf8
  New-Item -ItemType Directory -Force (Join-Path $gitRepo 'dist') | Out-Null
  Set-Content (Join-Path $gitRepo 'dist/bundle.js') 'ignored' -Encoding utf8
  $null = git -C $gitRepo add -A
  $null = git -C $gitRepo commit -q -m 'worker commit'

  # Uncommitted changes: non-ASCII filenames + rename + ignored path
  $cafe = 'caf' + [char]0x00E9 + '.txt'
  $cjk = ([char]0x65E5) + ([char]0x672C) + ([char]0x8A9E) + '.txt'
  Set-Content (Join-Path $gitRepo $cafe) 'espresso' -Encoding utf8
  Set-Content (Join-Path $gitRepo $cjk) 'nihongo' -Encoding utf8
  New-Item -ItemType Directory -Force (Join-Path $gitRepo 'node_modules') | Out-Null
  Set-Content (Join-Path $gitRepo 'node_modules/pkg.js') 'ignored' -Encoding utf8
  $null = git -C $gitRepo mv 'rename-src.txt' 'rename-dst.txt'

  $changed = @(Get-ChangedFiles $gitRepo $since $cfg -BaseSha $baseSha)
  Assert-True ($null -eq $script:ChangedFilesError) "ChangedFilesError should be null on valid repo, got '$($script:ChangedFilesError)'"
  Assert-True ($changed -contains $cafe) "non-ASCII accented path '$cafe' should be listed exactly (got: $($changed -join ', '))"
  Assert-True ($changed -contains $cjk) "non-ASCII CJK path '$cjk' should be listed exactly (got: $($changed -join ', '))"
  Assert-True ($changed -contains 'rename-dst.txt') "renamed destination 'rename-dst.txt' should be listed"
  Assert-True ($changed -notcontains 'rename-src.txt') "renamed source 'rename-src.txt' should not be listed as separate entry"
  Assert-True ($changed -notcontains 'e-src.txt') "renamed source should not be misparsed via Substring(3)"
  Assert-True ($changed -contains 'committed-after.txt') "committed change after BaseSha should be listed"
  Assert-True ($changed -contains $committedNonAscii) "committed non-ASCII change after BaseSha should be listed"
  Assert-True ($changed -notcontains 'dist/bundle.js') "ignored committed path 'dist/bundle.js' should be excluded"
  Assert-True ($changed -notcontains 'node_modules/pkg.js') "ignored untracked path 'node_modules/pkg.js' should be excluded"

  # Committed change after BaseSha is still listed even when $since is in the future
  $future = (Get-Date).AddMinutes(10)
  $changedFuture = @(Get-ChangedFiles $gitRepo $future $cfg -BaseSha $baseSha)
  Assert-True ($changedFuture -contains 'committed-after.txt') "BaseSha committed change should still be listed when since > mtime"

  # Invalid BaseSha is ignored gracefully without failing status listing
  $changedBadSha = @(Get-ChangedFiles $gitRepo $since $cfg -BaseSha '0000000deadbeef')
  Assert-True ($null -eq $script:ChangedFilesError) "invalid BaseSha should not set ChangedFilesError"
  Assert-True ($changedBadSha -contains $cafe) "status files should still be listed when BaseSha is invalid"

  # --- 3. Error cases: non-repo and broken git call set ChangedFilesError ---
  $nonRepo = Join-Path $tmp 'not-a-repo'
  New-Item -ItemType Directory -Force $nonRepo | Out-Null
  Set-Content (Join-Path $nonRepo 'plain.txt') 'hello' -Encoding utf8
  $resNonRepo = @(Get-ChangedFiles $nonRepo $since $cfg)
  if (-not (Test-Path (Join-Path $tmp '.git'))) {   # only meaningful when $tmp is not inside some repo
    Assert-True ($resNonRepo -contains 'plain.txt') "non-repo should fall back to a file scan (got: $($resNonRepo -join ', '))"
    Assert-True ($null -eq $script:ChangedFilesError) "non-repo is not an error"
  }

  # Subsequent valid call clears ChangedFilesError
  $null = Get-ChangedFiles $gitRepo $since $cfg
  Assert-True ($null -eq $script:ChangedFilesError) "valid call should reset ChangedFilesError to null"

  # Broken git repo (corrupt .git directory)
  $brokenRepo = Join-Path $tmp 'broken-repo'
  New-Item -ItemType Directory -Force (Join-Path $brokenRepo '.git') | Out-Null
  Set-Content (Join-Path $brokenRepo '.git/HEAD') 'not-a-valid-head' -Encoding utf8
  $resBroken = @(Get-ChangedFiles $brokenRepo $since $cfg)
  Assert-True ($resBroken.Count -eq 0) "broken git repo should return nothing"
  Assert-True ([bool]$script:ChangedFilesError) "broken git repo should set ChangedFilesError"
} finally {
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

# Test-ProcessAlive: a live process whose start time doesn't match the meta is a reused id, not the worker
$shellExe = (Get-Process -Id $PID).Path
$sleeper = Start-Process $shellExe -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 30' -PassThru -WindowStyle Hidden
try {
  $mine = [pscustomobject]@{ started = (Get-Date).AddSeconds(-2).ToString('o'); pid_start = $sleeper.StartTime.ToUniversalTime().ToString('o') }
  $stale = [pscustomobject]@{ started = (Get-Date).AddMinutes(-10).ToString('o'); pid_start = (Get-Date).AddMinutes(-10).ToUniversalTime().ToString('o') }
  $legacy = [pscustomobject]@{ started = (Get-Date).AddMinutes(-10).ToString('o') }
  Assert-True ([bool](Test-ProcessAlive $sleeper.Id $mine)) 'Test-ProcessAlive: matching start time is alive'
  Assert-True (-not (Test-ProcessAlive $sleeper.Id $stale)) 'Test-ProcessAlive: reused pid (pid_start mismatch) is not alive'
  Assert-True (-not (Test-ProcessAlive $sleeper.Id $legacy)) 'Test-ProcessAlive: process started long after meta.started is not alive'
  Assert-True ([bool](Test-ProcessAlive $sleeper.Id)) 'Test-ProcessAlive: without meta, any live pid counts'
} finally { Stop-Process -Id $sleeper.Id -Force -ErrorAction SilentlyContinue }
if ($failures.Count) {
  Write-Host "$($failures.Count) assertion(s) failed." -ForegroundColor Red
  exit 1
}
Write-Host 'PASS: lib.ps1 partial-result state, non-ASCII/rename paths, BaseSha diffs, and error handling.'
exit 0
