<#
Independent check of a finished task (the worker's own STATUS is only a claim).
  CHECK: runs the first `command` on the brief's Done-when line, in the task's work directory, with a timeout.
  SCOPE: lists files changed outside the task's Scope (files owned by other concurrent tasks are not counted).
Writes .orch/results/<Id>.check and prints its two lines.
#>
param([Parameter(Mandatory)][string]$Id, [string]$Root = (Get-Location).Path, [switch]$NoRun)
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$Root = (Resolve-Path $Root).Path
$orch = Join-Path $Root '.orch'
$brief = Join-Path $orch "tasks/$Id.md"
$meta = Get-Meta $orch $Id
if (-not $meta) { throw "No dispatch record for '$Id'." }
$wtMissing = $null
if ($meta.workdir -and (Test-Path $meta.workdir)) { $workdir = $meta.workdir }
elseif ($meta.worktree) { $wtMissing = if ($meta.workdir) { "$($meta.workdir)" } else { '(no workdir recorded)' }; $workdir = $null }
else { $workdir = $Root }

if ($wtMissing) {
  # a worktree task's results live only in its worktree: checking the repo root instead would be meaningless
  $check = "CHECK: FAIL (worktree missing: $wtMissing)"
  $scopeLine = 'SCOPE: unknown (worktree missing)'
  $lines = @($check, $scopeLine)
  $lines | Set-Content (Join-Path $orch "results/$Id.check") -Encoding utf8
  Write-Event $orch @{ ev = 'verify'; id = $Id; check = $check; scope = $scopeLine }
  $lines
  return
}

# ---------- CHECK ----------
$check = 'CHECK: none (no `command` on the Done-when line)'
$cmd = Get-TaskCheckCommand $orch $Id $meta   # snapshot from dispatch time, not the (worker-writable) brief
if ($cmd -and -not $NoRun) {
  # same runtime environment the worker had
  if ($meta.port_base) { $env:ORCH_PORT_BASE = "$($meta.port_base)" }
  $env:ORCH_TMP = Join-Path $orch "tmp/$Id"; $env:ORCH_TASK_ID = $Id
  $ps1 = Join-Path $orch "logs/$Id.verify.ps1"
  $out = Join-Path $orch "logs/$Id.verify.out"
  @"
`$ErrorActionPreference = 'Continue'
Set-Location -LiteralPath '$($workdir.Replace("'", "''"))'
`$global:LASTEXITCODE = 0
$cmd
if (-not `$?) { if (`$LASTEXITCODE -eq 0) { exit 1 } }
exit `$LASTEXITCODE
"@ | Set-Content $ps1 -Encoding utf8
  $sp = @{ FilePath = $script:PsExe; ArgumentList = "-NoProfile -ExecutionPolicy Bypass -File `"$ps1`""; PassThru = $true
    RedirectStandardOutput = $out; RedirectStandardError = "$out.err"; WorkingDirectory = $workdir }
  if ($script:OnWindows) { $sp.WindowStyle = 'Hidden' }
  $p = Start-Process @sp
  $null = $p.Handle   # keeps the handle so ExitCode is available after exit (.NET quirk)
  if (-not $p.WaitForExit([int]$cfg.verify_timeout_sec * 1000)) {
    if ($script:OnWindows) { taskkill /PID $p.Id /T /F 2>&1 | Out-Null } else { Stop-Process -Id $p.Id -Force }
    $check = "CHECK: FAIL (timed out after $($cfg.verify_timeout_sec)s) ``$cmd``"
  } else {
    $code = $p.ExitCode
    if ($code -eq 0) { $check = "CHECK: pass ``$cmd``" }
    else {
      $tail = @(Get-Content $out, "$out.err" -Tail 3 -ErrorAction SilentlyContinue | Where-Object { $_.Trim() }) -join ' | '
      if ($tail.Length -gt 220) { $tail = $tail.Substring(0, 220) + '...' }
      $check = "CHECK: FAIL (exit $code) ``$cmd`` :: $tail"
    }
  }
} elseif ($cmd) { $check = "CHECK: skipped ``$cmd``" }

# ---------- SCOPE ----------
$mine = if ($meta.readonly) { @() } else { @(Get-TaskScope $orch $Id $meta) }
$started = [datetime]$meta.started
$resFile = Join-Path $orch "results/$Id.md"
$others = @()
if (-not $meta.worktree) {
  # scopes of other tasks that overlapped in time in the shared tree
  Get-ChildItem "$orch/logs" -Filter '*.meta.json' | ForEach-Object {
    $m = Get-Content $_.FullName -Raw | ConvertFrom-Json
    if ($m.id -eq $Id -or $m.worktree) { return }
    $r = Join-Path $orch "results/$($m.id).md"
    if (-not (Test-Path $r) -or (Get-Item $r).LastWriteTime -ge $started) { $others += @(Get-TaskScope $orch $m.id $m) }
  }
}
# worktree tasks: also audit what the worker committed on its branch since dispatch. Not in the shared tree,
# where the advisor commits too and those commits are not the worker's.
$baseSha = if ($meta.worktree -and $meta.PSObject.Properties['base_sha'] -and $meta.base_sha) { "$($meta.base_sha)".Trim() } else { '' }
$changed = @(Get-ChangedFiles $workdir $started $cfg -AllGitChanges:([bool]$meta.worktree) -BaseSha $baseSha)
$gitErr = $script:ChangedFilesError
$declared = @()
if (Test-Path $resFile) {
  $fl = (Get-Content $resFile | Where-Object { $_ -match '^FILES:' } | Select-Object -First 1) -replace '^FILES:\s*', ''
  if ($fl -and $fl -notmatch '^(none|n/a|-)\s*$') { $declared = $fl -split ',' | ForEach-Object { ConvertTo-RelPath $_ } | Where-Object { $_ -and $_ -notmatch '^\.orch/' } }
}
$outside = @(($changed + $declared) | Sort-Object -Unique | Where-Object {
  -not (Test-InScope $_ $mine) -and -not (Test-InScope $_ $others) })
$scopeLine = if ($outside.Count) {
  $list = ($outside | Select-Object -First 8) -join ', '; if ($outside.Count -gt 8) { $list += " (+$($outside.Count - 8) more)" }
  if ($meta.readonly) { "SCOPE: VIOLATION read-only task changed: $list" } else { "SCOPE: OUTSIDE scope: $list" }
} elseif ($gitErr) {
  $e = ("$gitErr" -replace '\s+', ' ').Trim(); if ($e.Length -gt 150) { $e = $e.Substring(0, 150) }
  "SCOPE: unknown (git error: $e)"
} else { "SCOPE: ok ($($changed.Count) changed file(s)$(if ($meta.worktree) { ' in worktree' }))" }

$lines = @($check, $scopeLine)
$lines | Set-Content (Join-Path $orch "results/$Id.check") -Encoding utf8
Write-Event $orch @{ ev = 'verify'; id = $Id; check = $check; scope = $scopeLine }
$lines
