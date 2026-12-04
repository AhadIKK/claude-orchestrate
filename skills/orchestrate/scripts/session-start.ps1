# SessionStart hook: prints orchestration state so a new session picks up where the last one stopped
# without redoing or clobbering work. Prints nothing when the project has no .orch folder (zero tokens).
param([string]$Root = (Get-Location).Path)
$orch = Join-Path $Root '.orch'
if (-not (Test-Path $orch)) { exit 0 }
. "$PSScriptRoot\orch-lib.ps1"

"## Orchestration state (from .orch/, use the orchestrate skill to continue)"
$h = Join-Path $orch 'HANDOFF.md'
if (Test-Path $h) { Get-Content $h -TotalCount 40 }

$running = @(Get-RunningTasks $orch)
if ($running.Count) {
  "`n### Workers still running: do NOT dispatch on these files or reuse these ids"
  $running | ForEach-Object { "- $($_.Id) | $($_.Agent) | since $($_.Since) | scope: $($_.Scope -join ', ')" }
}

$since = if (Test-Path $h) { (Get-Item $h).LastWriteTime } else { [datetime]::MinValue }
$new = Get-ChildItem "$orch\results" -Filter *.md -ErrorAction SilentlyContinue | Where-Object LastWriteTime -gt $since
if ($new) {
  "`n### Results that landed after the last handoff update (review before building on them)"
  $new | ForEach-Object { "- $($_.BaseName): " + ((Get-Content $_.FullName -TotalCount 1) -join '') }
}
