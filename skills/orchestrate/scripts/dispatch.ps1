<#
Dispatch a task brief to a worker agent (non-blocking).
  -Agent agy|oc      Antigravity or OpenCode
  -Id    <task-id>   brief must exist at <Root>\.orch\tasks\<Id>.md
  -Model <name>      optional; "cheap" picks the cheap model from config.json
  -Root  <dir>       project root (default: current dir)
Prints one line: DISPATCHED <agent> <id> <model> <handle>
#>
param(
  [Parameter(Mandatory)][ValidateSet('agy','oc')][string]$Agent,
  [Parameter(Mandatory)][string]$Id,
  [string]$Model = '',
  [string]$Root = (Get-Location).Path,
  [switch]$Force   # dispatch even if a running task (maybe from another session) owns overlapping files
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\orch-lib.ps1"
$skill = Split-Path $PSScriptRoot -Parent
$cfg = Get-Content "$skill\config.json" -Raw | ConvertFrom-Json
$userCfg = Join-Path $HOME '.claude\orchestrate.config.json'   # user overrides survive plugin updates
if (Test-Path $userCfg) {
  (Get-Content $userCfg -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object {
    $cfg | Add-Member -NotePropertyName $_.Name -NotePropertyValue $_.Value -Force }
}
function X([string]$p) { [Environment]::ExpandEnvironmentVariables($p) }

$Root = (Resolve-Path $Root).Path
$orch = Join-Path $Root '.orch'
foreach ($d in 'tasks','results','logs') { New-Item -ItemType Directory -Force (Join-Path $orch $d) | Out-Null }
foreach ($f in 'board.md','messages.md') { $p = Join-Path $orch $f; if (-not (Test-Path $p)) { Set-Content $p "# $f`n" -Encoding utf8 } }

$brief = Join-Path $orch "tasks\$Id.md"
if (-not (Test-Path $brief)) { throw "Brief not found: $brief" }
$result = Join-Path $orch "results\$Id.md"

# Guard against interfering with work still running (this session or an earlier one).
if (-not $Force) {
  $running = @(Get-RunningTasks $orch)
  if ($running | Where-Object Id -eq $Id) { throw "Task '$Id' is still running. Wait for it, pick a new id, or use -Force." }
  $mine = @(Get-Scope $brief)
  if (-not $mine.Count) { throw "Brief has no 'Scope:' line; add one so file ownership can be checked." }
  foreach ($t in $running) {
    $hit = Test-ScopeOverlap $mine $t.Scope
    if ($hit) { throw "Scope conflict with running task '$($t.Id)' ($($t.Agent), since $($t.Since)): $hit. Wait for it or use -Force." }
  }
}
if (Test-Path $result) { Remove-Item $result -Force }
$handoff = Join-Path $orch 'HANDOFF.md'
if (-not (Test-Path $handoff)) { Copy-Item "$skill\handoff-template.md" $handoff }

# Append the worker contract once (keeps briefs short).
$body = Get-Content $brief -Raw
if ($body -notmatch 'Worker contract \(mandatory\)') {
  $c = (Get-Content "$skill\contract.md" -Raw).Replace('{AGENT}', $Agent).Replace('{ID}', $Id).Replace('{ROOT}', $Root)
  Set-Content $brief ($body.TrimEnd() + "`n" + $c) -Encoding utf8
}
$prompt = "Read the task brief at $brief and carry it out completely, following its Worker contract section."

if ($Agent -eq 'oc') {
  if (-not $Model) { $Model = $cfg.oc_model } elseif ($Model -eq 'cheap') { $Model = $cfg.oc_model_cheap }
  $exe = X $cfg.oc_exe
  if (-not (Test-Path $exe)) {
    $c = Get-Command opencode-cli, opencode -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $c) { throw "OpenCode CLI not found. Set oc_exe in config.json or put 'opencode' on PATH." }
    $exe = $c.Source
  }
  $log = Join-Path $orch "logs\$Id.log"
  if (Test-Path $log) { Remove-Item $log -Force }
  $argline = "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\oc-run.ps1`" -Exe `"$exe`" -Model `"$Model`" " +
             "-Fallback `"$($cfg.oc_fallback)`" -Id `"$Id`" -Prompt `"$prompt`" -Result `"$result`" -Log `"$log`""
  $p = Start-Process powershell.exe -ArgumentList $argline -WorkingDirectory $Root -WindowStyle Hidden -PassThru
  Set-Content (Join-Path $orch "logs\$Id.pid") $p.Id
  "DISPATCHED oc $Id $Model (fallback $($cfg.oc_fallback)) pid=$($p.Id)"
  return
}

# --- Antigravity ---
if (-not $Model) { $Model = $cfg.agy_model } elseif ($Model -eq 'cheap') { $Model = $cfg.agy_model_cheap }
$daemon = X $cfg.agy_daemon_dir
function Get-Hub {
  Get-ChildItem $daemon -Filter 'hub_*.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | ForEach-Object {
    $j = Get-Content $_.FullName -Raw | ConvertFrom-Json
    if (Get-Process -Id $j.pid -ErrorAction SilentlyContinue) { return $j }
  } | Select-Object -First 1
}
$hub = Get-Hub
if (-not $hub) {
  Start-Process (X $cfg.agy_app) | Out-Null
  for ($i = 0; $i -lt 45 -and -not $hub; $i++) { Start-Sleep 2; $hub = Get-Hub }
  if (-not $hub) { throw 'Antigravity language server did not start (is the app signed in?)' }
}
$env:ANTIGRAVITY_LS_ADDRESS = "127.0.0.1:$($hub.httpPort)"
$env:ANTIGRAVITY_CSRF_TOKEN = $hub.csrfToken
$ls = X $cfg.agy_ls
if (-not (Test-Path $ls)) { throw "Antigravity language server not found at $ls. Set agy_ls in config.json." }
$out = & $ls agentapi new-conversation "--model=$Model" "--title=orch-$Id" $prompt 2>&1 | Out-String
if ($out -match 'no available model') {   # model id not in this account's catalog: fall back to a tier alias
  $tier = if ($Model -eq $cfg.agy_model_cheap -or $Model -match 'flash') { 'flash' } else { 'pro' }
  $Model = "$tier (fallback)"
  $out = & $ls agentapi new-conversation "--model=$tier" "--title=orch-$Id" $prompt 2>&1 | Out-String
}
$m = [regex]::Match($out, '"conversationId":\s*"([^"]+)"')
if (-not $m.Success) { throw "Antigravity dispatch failed: $out" }
Set-Content (Join-Path $orch "logs\$Id.agy") $m.Groups[1].Value
"DISPATCHED agy $Id $Model conv=$($m.Groups[1].Value)"
