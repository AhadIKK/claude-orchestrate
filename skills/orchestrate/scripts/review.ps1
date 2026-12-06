<#
Review panel: send the same read-only review of a diff to several workers at once; the advisor then merges
their findings (read the NOTES of each result instead of the diff itself).
  -Range   git range to review, e.g. HEAD~1..HEAD or main...feature (default: uncommitted changes vs HEAD)
  -Agents  workers to ask (default: every available agent among oc, agy and the optional CLIs in config, max 3)
  -Focus   optional extra instruction, e.g. "security" or "error handling"
Prints "REVIEWERS: ..." and the review task ids; collect with wait.ps1 -Ids <ids>.
#>
param([string]$Range = '', [string[]]$Agents = @(), [string]$Focus = '', [string]$Root = (Get-Location).Path, [string]$Model = '')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/lib.ps1"

# Agents that look usable on this machine, in preference order: oc, agy, then the optional CLIs in config.
# Detection mirrors doctor.ps1 (install checks only; nothing is started).
function Get-AvailableAgents($cfg, [int]$Max = 3) {
  $found = @()
  $oc = X $cfg.oc_exe
  if (-not ($oc -and (Test-Path $oc))) { $oc = (Get-Command opencode-cli, opencode -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
  if ($oc) { $found += 'oc' }
  $ls = X $cfg.agy_ls
  # the agentapi wrapper lives next to the daemon dir (~/.gemini/antigravity/bin by default)
  $daemon = X $cfg.agy_daemon_dir
  $binDir = if ($daemon) { Join-Path (Split-Path $daemon -Parent) 'bin' } else { X '~/.gemini/antigravity/bin' }
  $wrap = Get-ChildItem $binDir -Filter 'agentapi*' -ErrorAction SilentlyContinue | Select-Object -First 1
  if (($ls -and (Test-Path $ls)) -or $wrap) { $found += 'agy' }
  if ($cfg.agents) {
    foreach ($a in $cfg.agents.PSObject.Properties) {
      if (Find-Exe @($a.Value.exe)) { $found += $a.Name }
    }
  }
  @($found | Select-Object -First $Max)
}

$Root = (Resolve-Path $Root).Path
if (-not (Test-GitRepo $Root)) { throw 'review.ps1 needs a git repository.' }
$orch = Join-Path $Root '.orch'; Initialize-Orch $orch
$diffCmd = if ($Range) { "git diff $Range" } else { 'git diff HEAD' }
$stat = (git -C $Root diff --stat @($(if ($Range) { $Range } else { 'HEAD' })) | Select-Object -Last 1)
if ($LASTEXITCODE -ne 0) { throw "git could not diff '$Range': $(($script:GitErr | Where-Object { $_ -match 'fatal' } | Select-Object -First 1))" }
if (-not $stat) { throw "Nothing to review: '$diffCmd' is empty." }

$list = @($Agents | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if (-not $list.Count) {
  $list = @(Get-AvailableAgents (Get-OrchConfig))
  if (-not $list.Count) { throw 'No review agents available (no OpenCode, Antigravity or optional CLI worker found). Run doctor.ps1 to see what is missing, or pass -Agents.' }
}
"REVIEWERS: $($list -join ', ')"

$stamp = Get-Date -Format 'MMdd-HHmm'
$ids = @()
foreach ($a in $list) {
  $id = "review-$stamp-$a"
  @"
# ${id}: code review
Goal: Review the changes shown by ``$diffCmd`` (run it in the work directory; $stat). Read surrounding code only where needed.
Look for: bugs, wrong logic, unhandled errors and edge cases, security problems, broken interfaces, missing tests.$(if ($Focus) { " Focus especially on: $Focus." })
Report only real defects, most severe first, max 10. No style nits, no praise. If there are none, say so.
Scope: read-only
Done-when: result written with findings under NOTES.
"@ | Set-Content (Join-Path $orch "tasks/$id.md") -Encoding utf8
  & "$PSScriptRoot/dispatch.ps1" -Agent $a -Id $id -Root $Root -ReadOnly -Model $Model
  $ids += $id
}
"REVIEW IDS: $($ids -join ',')"
