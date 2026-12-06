# review.ps1: automatic reviewer selection (Get-AvailableAgents) and an end-to-end read-only review via the mock.
#  1 only the mock is available -> REVIEWERS: mock, a read-only review task is dispatched, wait.ps1 collects it
#  2 nothing available          -> throws the doctor.ps1 message
# Real agents are hidden: oc_exe / agy_ls / agy_daemon_dir point at missing files, the built-in optional CLIs
# get missing exe names, and PATH entries holding an opencode CLI are dropped for the child shells.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/_lib/harness.ps1"

# Rewrites the throwaway user config so only the agents in $keep can be found.
function Set-OnlyAgents([string[]]$keep) {
  $file = $env:ORCH_USER_CONFIG
  $cfg = Get-Content $file -Raw | ConvertFrom-Json
  $missing = Join-Path ([IO.Path]::GetTempPath()) 'orch-test-missing'
  $cfg | Add-Member oc_exe "$missing/opencode-cli.exe" -Force
  $cfg | Add-Member agy_ls "$missing/language_server.exe" -Force
  $cfg | Add-Member agy_daemon_dir "$missing/antigravity/daemon" -Force
  foreach ($n in 'codex', 'gemini', 'aider', 'claude') {
    $cfg.agents | Add-Member $n ([pscustomobject]@{ exe = "orch-test-missing-$n" }) -Force
  }
  if ($keep -notcontains 'mock') { $cfg.agents.mock.exe = "orch-test-missing-mock" }
  $cfg | ConvertTo-Json -Depth 6 | Set-Content $file -Encoding utf8
}

$oldPath = $env:PATH
try {
  $sep = [IO.Path]::PathSeparator
  $env:PATH = (@($env:PATH -split [regex]::Escape($sep) | Where-Object {
    $_ -and -not (Get-ChildItem $_ -Filter 'opencode*' -ErrorAction SilentlyContinue | Select-Object -First 1)
  }) -join $sep)
  Use-MockAgent

  # ---- 1. only the mock -> REVIEWERS: mock, read-only dispatch, wait collects ----
  Set-OnlyAgents @('mock')
  $repo = New-TestRepo
  Set-Content (Join-Path $repo 'calc.txt') 'one' -Encoding ascii
  Invoke-TestGit $repo add -A | Out-Null
  Invoke-TestGit $repo commit -q -m base | Out-Null
  Set-Content (Join-Path $repo 'calc.txt') 'two' -Encoding ascii
  Invoke-TestGit $repo commit -q -am change | Out-Null
  $out = Invoke-Orch 'review.ps1' -Range 'HEAD~1..HEAD' -Root $repo
  Assert-True ($out -match '(?m)^REVIEWERS: mock\s*$') '1: prints REVIEWERS: mock' "`n--- output ---`n$out"
  $m = [regex]::Match($out, '(?m)^REVIEW IDS: (\S+)')
  Assert-True $m.Success '1: prints REVIEW IDS' "`n--- output ---`n$out"
  Assert-Contains $out 'DISPATCHED mock' '1: review task dispatched to the mock'
  if ($m.Success) {
    $id = $m.Groups[1].Value
    Assert-True ($id -match '^review-\d{4}-\d{4}-mock$') "1: review id names the mock ($id)"
    $brief = Get-Content (Join-Path $repo ".orch/tasks/$id.md") -Raw
    Assert-Contains $brief 'Scope: read-only' '1: review brief is read-only'
    Assert-Contains $brief 'git diff HEAD~1..HEAD' '1: review brief names the diff command'
    $res = Join-Path $repo ".orch/results/$id.md"
    $null = Wait-Until { (Test-Path $res) -and ((Get-Content $res -Raw) -match '(?m)^SUMMARY:') } 60
    Assert-True (Test-Path $res) '1: mock wrote a review result'
    $log = Get-Content (Join-Path $repo ".orch/logs/$id.log") -Raw -ErrorAction SilentlyContinue
    if ($log) { Assert-Contains $log 'readonly=True' '1: mock ran with its read-only args' }
    $w = Invoke-Orch 'wait.ps1' -Ids $id -Timeout 30 -Root $repo
    Assert-Contains $w 'DONE' '1: wait.ps1 collects the review as DONE'
    Assert-Contains $w 'mock line 1' '1: wait.ps1 shows the review NOTES'
    $status = @(Invoke-TestGit $repo status --porcelain)
    Assert-True ($status.Count -eq 0) "1: review changed no tracked files (got: $($status -join ', '))"
  }

  # ---- 2. nothing available -> doctor message ----
  Set-OnlyAgents @()
  $out = Invoke-Orch 'review.ps1' -Range 'HEAD~1..HEAD' -Root $repo
  Assert-Contains $out 'No review agents available' '2: throws when no agent is available'
  Assert-Contains $out 'doctor.ps1' '2: error names doctor.ps1'
  Assert-NotContains $out 'REVIEWERS:' '2: no reviewers printed'
  Assert-NotContains $out 'DISPATCHED' '2: nothing dispatched'
} finally {
  $env:PATH = $oldPath
  Remove-TestRepos
}

Complete-Test 'review panel picks available agents'
