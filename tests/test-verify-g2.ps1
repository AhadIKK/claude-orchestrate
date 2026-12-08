# Regression test for verify.ps1 / wait.ps1 robustness:
#  1. worktree task whose worktree is gone -> CHECK: FAIL (worktree missing) / SCOPE: unknown, no fallback to the repo root
#  2. worktree task: files the worker COMMITTED on its branch after base_sha are audited (out-of-scope -> OUTSIDE)
#     shared-tree task: the same kind of commit is NOT reported (the advisor commits there too)
#  3. git failure while listing changes -> SCOPE: unknown (git error: ...), never "SCOPE: ok"
#  4. wait.ps1 re-runs verify when results/<id>.md is newer than results/<id>.check
# Builds throwaway repos in $env:TEMP; no real agents. Runs on Windows PowerShell 5.1 and pwsh 7.
# never write into the real history or project registry, even when run on its own
if (-not $env:ORCH_HISTORY) { $env:ORCH_HISTORY = Join-Path ([IO.Path]::GetTempPath()) ('orch-history-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.jsonl') }
if (-not $env:ORCH_PROJECTS) { $env:ORCH_PROJECTS = Join-Path ([IO.Path]::GetTempPath()) ('orch-projects-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt') }
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
$verify = Join-Path $repoRoot 'skills/orchestrate/scripts/verify.ps1'
$wait = Join-Path $repoRoot 'skills/orchestrate/scripts/wait.ps1'
$failures = New-Object System.Collections.ArrayList

function Assert-True([bool]$cond, [string]$what, [string]$detail = '') {
  if (-not $cond) { Write-Host "FAIL: $what $detail" -ForegroundColor Red; [void]$failures.Add($what) }
}
function Assert-Contains([string]$haystack, [string]$needle, [string]$what) {
  Assert-True $haystack.Contains($needle) $what "(missing: $needle)`n--- output ---`n$haystack"
}
function Assert-NotContains([string]$haystack, [string]$needle, [string]$what) {
  Assert-True (-not $haystack.Contains($needle)) $what "(unexpected: $needle)`n--- output ---`n$haystack"
}
function Invoke-Git([string]$dir) {
  $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $out = & git -C $dir -c user.name=test -c user.email=test@example.invalid -c core.autocrlf=false @args 2>&1 }
  finally { $ErrorActionPreference = $eap }
  if ($LASTEXITCODE -ne 0) { throw "git $($args -join ' ') failed: $out" }
  $out | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }
}
function New-Orch([string]$root) {
  $orch = Join-Path $root '.orch'
  foreach ($d in 'tasks', 'results', 'logs') { New-Item -ItemType Directory -Force (Join-Path $orch $d) | Out-Null }
  $orch
}
function Write-Task([string]$orch, [string]$id, [hashtable]$meta, [string]$filesLine = 'none') {
  Set-Content (Join-Path $orch "tasks/$id.md") "# $id`nScope: in.txt`n" -Encoding utf8
  $meta['id'] = $id; $meta['agent'] = 'test'; $meta['model'] = 'test-model'
  if (-not $meta.ContainsKey('scope')) { $meta['scope'] = @('in.txt') }
  ($meta | ConvertTo-Json -Depth 5) | Set-Content (Join-Path $orch "logs/$id.meta.json") -Encoding utf8
  Set-Content (Join-Path $orch "results/$id.md") @('STATUS: done', "SUMMARY: test $id", "FILES: $filesLine", 'VERIFY: none', 'NOTES: none') -Encoding utf8
}
function New-Repo([string]$dir) {
  New-Item -ItemType Directory -Force $dir | Out-Null
  Invoke-Git $dir init -q | Out-Null
  Set-Content (Join-Path $dir '.gitignore') '.orch/' -Encoding utf8
  Set-Content (Join-Path $dir 'in.txt') 'base' -Encoding utf8
  Invoke-Git $dir add -A | Out-Null
  Invoke-Git $dir commit -q -m base | Out-Null
  "$(Invoke-Git $dir rev-parse HEAD)".Trim()
}
function Get-Out([scriptblock]$sb) { (& $sb 2>&1 | Out-String) }

$tmp = Join-Path $env:TEMP ('orch-verify-g2-' + [guid]::NewGuid().ToString('N'))
try {
  # ---------------- 1. worktree missing ----------------
  $r1 = Join-Path $tmp 'r1'
  $null = New-Repo $r1
  $o1 = New-Orch $r1
  $gone = Join-Path $tmp 'r1-wt-gone'
  $marker = Join-Path $r1 'ran-in-root.txt'
  Write-Task $o1 'wtgone' @{ worktree = $true; workdir = $gone; started = (Get-Date).AddMinutes(-5).ToString('o')
    check_cmd = "Set-Content '$($marker.Replace("'", "''"))' x" }
  $out = Get-Out { & $verify -Id wtgone -Root $r1 }
  Assert-Contains $out "CHECK: FAIL (worktree missing: $gone)" 'missing worktree -> CHECK FAIL names the path'
  Assert-Contains $out 'SCOPE: unknown (worktree missing)' 'missing worktree -> SCOPE unknown'
  Assert-NotContains $out 'SCOPE: ok' 'missing worktree never reports SCOPE ok'
  Assert-True (-not (Test-Path $marker)) 'missing worktree: check command is not run in the repo root'
  $chk = @(Get-Content (Join-Path $o1 'results/wtgone.check'))
  Assert-True ($chk.Count -eq 2 -and $chk[1] -eq 'SCOPE: unknown (worktree missing)') 'missing worktree: .check file written' "($($chk -join ' | '))"

  # ---------------- 2a. worktree task: committed out-of-scope file is reported ----------------
  $r2 = Join-Path $tmp 'r2'
  $base2 = New-Repo $r2
  $o2 = New-Orch $r2
  $wt = Join-Path $tmp 'r2-wt'
  Invoke-Git $r2 worktree add -q -b orch-wt $wt | Out-Null
  $started2 = (Get-Date).AddSeconds(-2).ToString('o')
  Set-Content (Join-Path $wt 'other.txt') 'worker commit' -Encoding utf8
  Set-Content (Join-Path $wt 'in.txt') 'in scope change' -Encoding utf8
  Invoke-Git $wt add -A | Out-Null
  Invoke-Git $wt commit -q -m 'worker commit' | Out-Null
  Write-Task $o2 'wtc' @{ worktree = $true; workdir = $wt; base_sha = $base2; started = $started2 }
  $out = Get-Out { & $verify -Id wtc -Root $r2 -NoRun }
  Assert-Contains $out 'SCOPE: OUTSIDE scope: other.txt' 'worktree task: committed out-of-scope file is OUTSIDE scope'
  Assert-NotContains $out 'in.txt' 'worktree task: committed in-scope file is not flagged'

  # worktree task without a base_sha in its meta still works (older metas)
  Write-Task $o2 'wtnobase' @{ worktree = $true; workdir = $wt; started = $started2 }
  $out = Get-Out { & $verify -Id wtnobase -Root $r2 -NoRun }
  Assert-Contains $out 'SCOPE: ok' 'worktree task without base_sha: clean tree -> SCOPE ok'

  # ---------------- 2b. shared-tree task: the same commit is NOT reported ----------------
  $r3 = Join-Path $tmp 'r3'
  $base3 = New-Repo $r3
  $o3 = New-Orch $r3
  $started3 = (Get-Date).AddSeconds(-2).ToString('o')
  Set-Content (Join-Path $r3 'other.txt') 'advisor commit' -Encoding utf8
  Invoke-Git $r3 add -A | Out-Null
  Invoke-Git $r3 commit -q -m 'advisor commit' | Out-Null
  Write-Task $o3 'shared' @{ worktree = $false; workdir = $r3; base_sha = $base3; started = $started3 }
  $out = Get-Out { & $verify -Id shared -Root $r3 -NoRun }
  Assert-NotContains $out 'other.txt' 'shared-tree task: commit after base_sha is not reported'
  Assert-Contains $out 'SCOPE: ok' 'shared-tree task: SCOPE ok'

  # shared-tree task whose workdir is gone still falls back to the root (only worktrees fail)
  Write-Task $o3 'sharedgone' @{ worktree = $false; workdir = (Join-Path $tmp 'nope'); started = $started3 }
  $out = Get-Out { & $verify -Id sharedgone -Root $r3 -NoRun }
  Assert-NotContains $out 'worktree missing' 'shared-tree task with missing workdir does not report worktree missing'

  # ---------------- 3. git error -> SCOPE unknown ----------------
  $r4 = Join-Path $tmp 'r4'
  New-Item -ItemType Directory -Force $r4 | Out-Null
  $o4 = New-Orch $r4
  $broken = Join-Path $tmp 'r4-broken'
  New-Item -ItemType Directory -Force $broken | Out-Null
  Set-Content (Join-Path $broken '.git') ('gitdir: ' + (Join-Path $tmp 'no-such-gitdir') + ' ' + ('x' * 300)) -Encoding ascii
  Write-Task $o4 'giterr' @{ worktree = $false; workdir = $broken; started = (Get-Date).AddMinutes(-1).ToString('o') }
  $out = Get-Out { & $verify -Id giterr -Root $r4 -NoRun }
  Assert-Contains $out 'SCOPE: unknown (git error: ' 'git failure -> SCOPE unknown (git error)'
  Assert-NotContains $out 'SCOPE: ok' 'git failure never reports SCOPE ok'
  $line = @($out -split "`r?`n" | Where-Object { $_ -like 'SCOPE: unknown (git error: *' })[0]
  if ($line) {
    $msg = $line.Substring('SCOPE: unknown (git error: '.Length).TrimEnd(')')
    Assert-True ($msg.Length -gt 0 -and $msg.Length -le 150) 'git error message is 1..150 chars' "(length $($msg.Length))"
  }

  # ---------------- 4. wait.ps1 re-verifies a rewritten result ----------------
  $r5 = Join-Path $tmp 'r5'
  $null = New-Repo $r5
  $o5 = New-Orch $r5
  Write-Task $o5 'rw' @{ worktree = $false; workdir = $r5; started = (Get-Date).AddMinutes(-1).ToString('o') }
  $chk5 = Join-Path $o5 'results/rw.check'
  $res5 = Join-Path $o5 'results/rw.md'
  Set-Content $chk5 @('CHECK: stale-marker', 'SCOPE: stale-marker') -Encoding utf8
  # check newer than result -> printed as is
  (Get-Item $res5).LastWriteTime = (Get-Date).AddMinutes(-3)
  (Get-Item $chk5).LastWriteTime = (Get-Date).AddMinutes(-2)
  $out = Get-Out { & $wait -Ids rw -Timeout 0 -Root $r5 }
  Assert-Contains $out 'CHECK: stale-marker' 'wait: up-to-date check is printed without re-verifying'
  # result rewritten after the check -> verify runs again and replaces the check
  Set-Content $res5 @('STATUS: done', 'SUMMARY: rewritten result', 'FILES: none', 'VERIFY: none', 'NOTES: none') -Encoding utf8
  (Get-Item $res5).LastWriteTime = (Get-Date).AddMinutes(-1)
  $out = Get-Out { & $wait -Ids rw -Timeout 0 -Root $r5 }
  Assert-NotContains $out 'stale-marker' 'wait: stale check is not printed'
  Assert-Contains $out 'SCOPE: ok' 'wait: fresh verify output is printed'
  Assert-NotContains (Get-Content $chk5 -Raw) 'stale-marker' 'wait: .check file is rewritten'
} finally {
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count) {
  Write-Host "$($failures.Count) assertion(s) failed." -ForegroundColor Red
  exit 1
}
Write-Host 'PASS: verify.ps1 worktree/base_sha/git-error handling and wait.ps1 re-verify.'
exit 0
