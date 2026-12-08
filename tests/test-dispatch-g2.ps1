# Regression test for 1206-dispatch-g2.
#  1) Six dispatch.ps1 runs started at (nearly) the same moment must reserve six DISTINCT
#     port_base values. Ports used to be read from logs/*.meta.json, which only appear after
#     the worker starts, so parallel dispatches all picked the same block.
#  2) A (re)dispatch must delete stale per-task derived files (agystate, tokens, verify.ps1,
#     verify.out, verify.out.err).
# The dispatches point at a fake CLI agent registered through a temporary user config, which is
# restored afterwards. Runs on Windows PowerShell 5.1 and pwsh 7.
# never write into the real history or project registry, even when run on its own
if (-not $env:ORCH_HISTORY) { $env:ORCH_HISTORY = Join-Path ([IO.Path]::GetTempPath()) ('orch-history-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.jsonl') }
if (-not $env:ORCH_PROJECTS) { $env:ORCH_PROJECTS = Join-Path ([IO.Path]::GetTempPath()) ('orch-projects-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt') }
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$dispatch = Join-Path $repo 'skills/orchestrate/scripts/dispatch.ps1'
$psExe = (Get-Process -Id $PID).Path
$failures = New-Object System.Collections.ArrayList

function Assert-True([bool]$cond, [string]$what) {
  if (-not $cond) {
    Write-Host "FAIL: $what" -ForegroundColor Red
    [void]$failures.Add($what)
  }
}
function Assert-Contains([string]$haystack, [string]$needle, [string]$what) {
  if (-not $haystack.Contains($needle)) {
    Write-Host "FAIL: $what (missing: $needle)" -ForegroundColor Red
    [void]$failures.Add($what)
  }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('orch-dispatch-g2-' + [guid]::NewGuid().ToString('N'))
# never touch the real user config: point the scripts (and child dispatches) at a throwaway one
$userCfg = Join-Path $tmp 'user-config/orchestrate.config.json'
$env:ORCH_USER_CONFIG = $userCfg
$cfgDir = Split-Path $userCfg -Parent
$hadCfg = $false
$backupBytes = $null
$createdCfgDir = $false
$startedProcs = New-Object System.Collections.ArrayList

function Start-Dispatch([string]$id) {
  $out = Join-Path $tmp "$id.out.txt"
  $err = Join-Path $tmp "$id.err.txt"
  $argList = "-NoProfile -ExecutionPolicy Bypass -File `"$dispatch`" -Agent faketest -Id $id -Root `"$tmp`" -Force"
  $p = Start-Process -FilePath $psExe -ArgumentList $argList -PassThru -WindowStyle Hidden `
    -RedirectStandardOutput $out -RedirectStandardError $err
  [void]$startedProcs.Add($p)
  [pscustomobject]@{ Proc = $p; Out = $out; Err = $err; Id = $id }
}
function Wait-Dispatch($d, [int]$seconds = 60) {
  $null = $d.Proc.Handle   # cache the handle so ExitCode survives (Start-Process quirk)
  if (-not $d.Proc.WaitForExit($seconds * 1000)) {
    try { Stop-Process -Id $d.Proc.Id -Force -ErrorAction SilentlyContinue } catch { }
    Assert-True $false "dispatch $($d.Id) finished within $seconds s"
    return
  }
  # Windows PowerShell 5.1 sometimes loses ExitCode when a short-lived child exits before the
  # parent drains the redirected streams, so fall back to the dispatch's own success marker.
  $code = $d.Proc.ExitCode
  $outText = @(Get-Content $d.Out -ErrorAction SilentlyContinue) -join "`n"
  $errText = @(Get-Content $d.Err -ErrorAction SilentlyContinue) -join "`n"
  Assert-True ($null -eq $code -or $code -eq 0) "dispatch $($d.Id) exited 0 (got $($code): $($errText.Trim()))"
  Assert-Contains $outText "DISPATCHED faketest $($d.Id)" "dispatch $($d.Id) printed its DISPATCHED line"
  Assert-True ([string]::IsNullOrWhiteSpace($errText)) "dispatch $($d.Id) wrote nothing to stderr (got: $($errText.Trim()))"
}
function Wait-Results([string[]]$ids, [int]$seconds = 90) {
  $deadline = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $deadline) {
    $done = @($ids | Where-Object { Test-Path (Join-Path $orc "results/$_.md") })
    if ($done.Count -eq $ids.Count) { return $true }
    Start-Sleep -Milliseconds 200
  }
  return $false
}

try {
  New-Item -ItemType Directory -Force $tmp | Out-Null

  # ---- throwaway git repo with six briefs ----
  $git = (Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
  if (-not $git) { throw 'git not found; this test needs a git repository.' }
  & $git -C $tmp init -q 2>$null | Out-Null
  Set-Content (Join-Path $tmp 'README.md') 'throwaway repo for the dispatch test' -Encoding utf8
  & $git -C $tmp -c user.email=orch@example.com -c user.name=orch add -A 2>$null | Out-Null
  & $git -C $tmp -c user.email=orch@example.com -c user.name=orch commit -q -m init 2>$null | Out-Null

  $orc = Join-Path $tmp '.orch'
  foreach ($d in 'tasks', 'results', 'logs', 'tmp') { New-Item -ItemType Directory -Force (Join-Path $orc $d) | Out-Null }
  $ids = @('g2-1', 'g2-2', 'g2-3', 'g2-4', 'g2-5', 'g2-6')
  foreach ($id in $ids) {
    Set-Content (Join-Path $orc "tasks/$id.md") @(
      "# $id",
      "Scope: $id.txt",
      'Done-when: `exit 0`'
    ) -Encoding utf8
  }

  # ---- fake CLI agent: writes a done result file and exits ----
  $fake = Join-Path $tmp 'fake-agent.ps1'
  $fakeBody = @'
param()
$prompt = ($args | Where-Object { $_ -match 'Read the task brief at ' } | Select-Object -Last 1)
if (-not $prompt) { Write-Error 'fake agent: prompt not found'; exit 1 }
$m = [regex]::Match([string]$prompt, 'Read the task brief at (.+?) and carry')
if (-not $m.Success) { Write-Error 'fake agent: brief path not found'; exit 1 }
$brief = $m.Groups[1].Value
$id = [IO.Path]::GetFileNameWithoutExtension($brief)
$orch = Split-Path (Split-Path $brief -Parent) -Parent
Start-Sleep -Milliseconds 300
Set-Content (Join-Path $orch "results/$id.md") "STATUS: done`nSUMMARY: fake worker $id`nFILES: none`nNOTES: none`n" -Encoding utf8
exit 0
'@
  Set-Content $fake $fakeBody -Encoding utf8

  # ---- temporary user config pointing at the fake agent (restored in finally) ----
  if (Test-Path $userCfg) { $hadCfg = $true; $backupBytes = [IO.File]::ReadAllBytes($userCfg) }
  if (-not (Test-Path $cfgDir)) { New-Item -ItemType Directory -Force $cfgDir | Out-Null; $createdCfgDir = $true }
  $testCfg = [ordered]@{
    port_base_start = 20040
    agents = [ordered]@{
      faketest = [ordered]@{
        exe = $psExe
        args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $fake)
        model_flag = ''; prompt_flag = $null; model = ''; model_cheap = ''; fallback = ''
      }
    }
  }
  $testCfg | ConvertTo-Json -Depth 6 | Set-Content $userCfg -Encoding utf8

  # ---- six dispatches in parallel: ports must be distinct ----
  $runs = @($ids | ForEach-Object { Start-Dispatch $_ })
  foreach ($r in $runs) { Wait-Dispatch $r }
  Assert-True (Wait-Results $ids) 'all six fake workers wrote their result files'

  $ports = @()
  foreach ($id in $ids) {
    $mf = Join-Path $orc "logs/$id.meta.json"
    Assert-True (Test-Path $mf) "meta written for $id"
    if (Test-Path $mf) {
      try {
        $m = Get-Content $mf -Raw | ConvertFrom-Json
        Assert-True ($null -ne $m.port_base) "meta for $id has port_base"
        $ports += [int]$m.port_base
      } catch { Assert-True $false "meta for $id is valid JSON" }
    }
  }
  $distinct = @($ports | Sort-Object -Unique)
  Assert-True ($ports.Count -eq 6) "six port_base values found (got $($ports -join ','))"
  Assert-True ($distinct.Count -eq $ports.Count) "port_base values are distinct (got $($ports -join ','))"
  foreach ($id in $ids) {
    $res = Join-Path $orc "results/$id.md"
    if (Test-Path $res) { Assert-Contains (Get-Content $res -Raw) 'STATUS: done' "result for $id says done" }
  }

  # ---- re-dispatch must drop stale derived files ----
  $id = $ids[0]
  $staleNames = @("$id.agystate.json", "$id.tokens.json", "$id.verify.ps1", "$id.verify.out", "$id.verify.out.err")
  foreach ($n in $staleNames) { Set-Content (Join-Path $orc "logs/$n") 'stale' -Encoding utf8 }
  $re = Start-Dispatch $id
  Wait-Dispatch $re
  Assert-True (Wait-Results @($id)) "re-dispatched fake worker wrote $id result"
  foreach ($n in $staleNames) {
    Assert-True (-not (Test-Path (Join-Path $orc "logs/$n"))) "stale logs/$n removed on re-dispatch"
  }
} finally {
  try {
    if ($hadCfg -and $null -ne $backupBytes) { [IO.File]::WriteAllBytes($userCfg, $backupBytes) }
    elseif (Test-Path $userCfg) { Remove-Item $userCfg -Force }
    if ($createdCfgDir -and (Test-Path $cfgDir) -and -not (Get-ChildItem $cfgDir -Force)) { Remove-Item $cfgDir -Force }
  } catch { Write-Host "WARN: could not restore $userCfg : $_" -ForegroundColor Yellow }
  foreach ($p in $startedProcs) { try { if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } } catch { } }
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count) {
  Write-Host "$($failures.Count) assertion(s) failed." -ForegroundColor Red
  exit 1
}
Write-Host 'PASS: parallel dispatches reserve distinct ports; re-dispatch drops stale derived files.'
exit 0
