# SessionStart hook: prints orchestration state so a new session continues where the last one stopped
# without redoing or clobbering work. Prints nothing when the project has no .orch folder (zero tokens).
param([string]$Root = (Get-Location).Path)
$orch = Join-Path $Root '.orch'
if (-not (Test-Path $orch)) { exit 0 }
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig

"## Orchestration state (.orch/). Use the orchestrate skill to continue; scripts: $($PSScriptRoot.Replace('\', '/'))"
$h = Join-Path $orch 'HANDOFF.md'
if (Test-Path $h) { Get-Content $h -TotalCount 40 }

$tasks = @(Get-AllTasks $orch $cfg)
$live = @($tasks | Where-Object { $_.State -in 'running', 'stalled' })
if ($live.Count) {
  "`n### Workers still running: do NOT reuse these ids or touch their scope"
  $live | ForEach-Object {
    $sc = (Get-Scope (Join-Path $orch "tasks/$($_.Id).md")) -join ', '
    "- $($_.Id) | $($_.Agent) | $($_.State), idle $($_.IdleMin)m | scope: $sc$(if ($_.Meta.worktree) { ' (worktree)' })"
  }
}
$dead = @($tasks | Where-Object State -eq 'dead')
if ($dead.Count) { "`n### Dead workers (no result; scope released): $(($dead | ForEach-Object Id) -join ', '). Re-dispatch, cancel.ps1, or do it yourself." }
$since = if (Test-Path $h) { (Get-Item $h).LastWriteTime } else { [datetime]::MinValue }
$new = @(Get-ChildItem "$orch/results" -Filter *.md -ErrorAction SilentlyContinue | Where-Object LastWriteTime -gt $since)
if ($new.Count) {
  "`n### Results that landed after the last handoff update (review before building on them)"
  $new | ForEach-Object {
    $chk = Join-Path $orch "results/$($_.BaseName).check"
    $first = (Get-Content $_.FullName -TotalCount 1) -join ''
    "- $($_.BaseName): $first" + $(if (Test-Path $chk) { ' | ' + ((Get-Content $chk) -join ' | ') } elseif ($first -notmatch 'cancelled') { ' | not verified yet (wait.ps1 verifies)' })
  }
}
$wts = @($tasks | Where-Object { $_.Meta.worktree -and (Test-Path $_.Meta.workdir) -and $_.State -notin 'running', 'stalled' })
if ($wts.Count) { "`n### Worktrees waiting for integrate.ps1: $(($wts | ForEach-Object Id) -join ', ')" }
