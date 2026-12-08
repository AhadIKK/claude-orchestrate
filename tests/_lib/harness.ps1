<#
Shared helpers for tests/test-*.ps1. Dot-source:  . "$PSScriptRoot/_lib/harness.ps1"
Runs on Windows PowerShell 5.1 and PowerShell 7 (Windows, Linux, macOS). No real agents are used.

  $S                              path to skills/orchestrate/scripts
  New-TestRepo [-NoGit]           throwaway project in the temp dir (git repo with one commit unless -NoGit), returns its path
  Use-MockAgent [-Model m] [-Fallback f] [-Settings @{..}]
                                  registers agent "mock" (tests/_lib/mock-worker.ps1) in a throwaway user config
                                  via ORCH_USER_CONFIG; never touches ~/.claude/orchestrate.config.json
  New-Brief $repo $id @(lines)    writes .orch/tasks/<id>.md
  Invoke-Orch <script> @args      runs a skill script in a child shell, returns its output as one string
  Assert-True / Assert-Contains / Assert-NotContains / Complete-Test
  Remove-TestRepos                cleanup (call in finally)
#>
$ErrorActionPreference = 'Stop'
$script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$S = Join-Path $script:RepoRoot 'skills/orchestrate/scripts'
$script:Mock = Join-Path $PSScriptRoot 'mock-worker.ps1'
$script:Shell = (Get-Process -Id $PID).Path
$script:Failures = New-Object System.Collections.ArrayList
$script:TestDirs = New-Object System.Collections.ArrayList
# skip the .orch/board.md refresh after each dispatch/wait/cancel/integrate: it costs a second per call;
# tests of the board itself remove this (Remove-Item Env:ORCH_NO_BOARD)
$env:ORCH_NO_BOARD = '1'
# never write test runs into the real routing history (~/.claude/orchestrate/history.jsonl)
if (-not $env:ORCH_PROJECTS) { $env:ORCH_PROJECTS = Join-Path ([IO.Path]::GetTempPath()) ("orch-projects-test-" + [guid]::NewGuid().ToString("N").Substring(0, 8) + ".txt") }
if (-not $env:ORCH_HISTORY) { $env:ORCH_HISTORY = Join-Path ([IO.Path]::GetTempPath()) ("orch-history-test-" + [guid]::NewGuid().ToString("N").Substring(0, 8) + ".jsonl") }

function Assert-True([bool]$cond, [string]$what, [string]$detail = '') {
  if ($cond) { Write-Host "  ok   $what" } else { Write-Host "  FAIL $what $detail" -ForegroundColor Red; [void]$script:Failures.Add($what) }
}
function Assert-Contains([string]$haystack, [string]$needle, [string]$what) {
  Assert-True $haystack.Contains($needle) $what "(missing: $needle)`n--- output ---`n$haystack"
}
function Assert-NotContains([string]$haystack, [string]$needle, [string]$what) {
  Assert-True (-not $haystack.Contains($needle)) $what "(unexpected: $needle)`n--- output ---`n$haystack"
}
function Complete-Test([string]$name) {
  if ($script:Failures.Count) { Write-Host "FAIL: $name ($($script:Failures.Count) failed)" -ForegroundColor Red; exit 1 }
  Write-Host "PASS: $name"; exit 0
}

function Invoke-TestGit([string]$dir) {
  $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $out = & git -C $dir -c user.name=test -c user.email=test@example.invalid -c core.autocrlf=false @args 2>&1 }
  finally { $ErrorActionPreference = $eap }
  if ($LASTEXITCODE -ne 0) { throw "git $($args -join ' ') failed: $out" }
  $out | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }
}

function New-TestRepo([switch]$NoGit) {
  $d = Join-Path ([IO.Path]::GetTempPath()) ('orch-test-' + [guid]::NewGuid().ToString('N').Substring(0, 10))
  New-Item -ItemType Directory -Force (Join-Path $d '.orch/tasks') | Out-Null
  [void]$script:TestDirs.Add($d)
  Set-Content (Join-Path $d '.gitignore') '.orch/' -Encoding ascii
  Set-Content (Join-Path $d 'README.txt') 'test repo' -Encoding ascii
  if (-not $NoGit) {
    Invoke-TestGit $d init -q | Out-Null
    Invoke-TestGit $d add -A | Out-Null
    Invoke-TestGit $d commit -q -m init | Out-Null
  }
  # worktrees are created next to the repo: <repo>.orch-worktrees
  [void]$script:TestDirs.Add("$d.orch-worktrees")
  $d
}

function Use-MockAgent([string]$Model = '', [string]$Fallback = '', [hashtable]$Settings = @{}) {
  $dir = Join-Path ([IO.Path]::GetTempPath()) ('orch-cfg-' + [guid]::NewGuid().ToString('N').Substring(0, 10))
  New-Item -ItemType Directory -Force $dir | Out-Null
  [void]$script:TestDirs.Add($dir)
  $mockArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:Mock)
  $cfg = [ordered]@{ stall_minutes = 1; dead_minutes = 2; verify_timeout_sec = 60
    agents = @{ mock = [ordered]@{ exe = $script:Shell; args = $mockArgs; readonly_args = @($mockArgs + '--readonly')
      model_flag = '--model'; prompt_flag = '-p'; model = $Model; model_cheap = $Model; fallback = $Fallback } } }
  foreach ($k in $Settings.Keys) { $cfg[$k] = $Settings[$k] }
  $file = Join-Path $dir 'orchestrate.config.json'
  $cfg | ConvertTo-Json -Depth 6 | Set-Content $file -Encoding utf8
  $env:ORCH_USER_CONFIG = $file
}

function New-Brief([string]$repo, [string]$id, [string[]]$lines) {
  Set-Content (Join-Path $repo ".orch/tasks/$id.md") (@("# ${id}: test task") + $lines) -Encoding utf8
}

# Runs a skill script in a child shell (so a throw or exit can't end the test) and returns stdout+stderr.
function Invoke-Orch([string]$script) {
  $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { $out = & $script:Shell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $S $script) @args 2>&1 | ForEach-Object { "$_" } }
  finally { $ErrorActionPreference = $eap }
  ($out -join "`n")
}

# Waits until a condition script block returns true (or the timeout passes). Returns the last value.
function Wait-Until([scriptblock]$cond, [int]$seconds = 60) {
  $end = (Get-Date).AddSeconds($seconds)
  do { $v = & $cond; if ($v) { return $v }; Start-Sleep -Milliseconds 500 } while ((Get-Date) -lt $end)
  & $cond
}

function Remove-TestRepos {
  foreach ($d in $script:TestDirs) {
    if (Test-Path $d) {
      # worktrees first so git doesn't keep them registered
      Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue
    }
  }
  Remove-Item Env:ORCH_USER_CONFIG -ErrorAction SilentlyContinue
}
