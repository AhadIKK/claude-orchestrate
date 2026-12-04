<#
Run report: per task agent, model, duration, outcome, independent check, and worker tokens/cost where the
worker reports them: OpenCode JSON logs, Antigravity conversation metadata (fetched while Antigravity is running,
then cached). Other CLI workers show n/a.
  -Out file.md   also save the report as Markdown
#>
param([string]$Root = (Get-Location).Path, [string]$Out)
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$orch = Get-OrchDir $Root
if (-not (Test-Path "$orch/tasks")) { 'No .orch/tasks in this project.'; return }
$rows = foreach ($t in (Get-AllTasks $orch $cfg | Where-Object Meta)) {
  $res = Join-Path $orch "results/$($t.Id).md"
  $end = if (Test-Path $res) { (Get-Item $res).LastWriteTime } elseif ($t.State -eq 'dead') { Get-LastActivity $orch $t.Meta $cfg } else { Get-Date }
  $tok = if ($t.Meta.conv) { Get-AgyTokens $orch $t.Meta $cfg } else { Get-LogTokens (Join-Path $orch "logs/$($t.Id).log") }
  $chk = Join-Path $orch "results/$($t.Id).check"
  $c = if (Test-Path $chk) { ((Get-Content $chk) -join ' ') -creplace 'CHECK: (\w+).*SCOPE: (\w+).*', '$1/$2' } else { '-' }
  [pscustomobject]@{ Task = $t.Id; Agent = $t.Agent; Model = $t.Model; Outcome = $t.State; Check = $c
    Minutes = [math]::Round(($end - $t.Started).TotalMinutes, 1); Retries = [int]$t.Meta.retries
    InTok = if ($tok.found) { $tok.input } else { $null }; OutTok = if ($tok.found) { $tok.output } else { $null }
    CacheTok = if ($tok.found) { $tok.cache_read } else { $null }; Cost = if ($tok.found) { [math]::Round($tok.cost, 4) } else { $null } }
}
if (-not $rows) { 'No dispatched tasks yet.'; return }
$md = @('| Task | Agent | Model | Outcome | Check/Scope | Min | Retries | In tok | Out tok | Cache tok | Cost |', '|---|---|---|---|---|---|---|---|---|---|---|')
$md += $rows | ForEach-Object { "| $($_.Task) | $($_.Agent) | $($_.Model) | $($_.Outcome) | $($_.Check) | $($_.Minutes) | $($_.Retries) | $(if ($null -ne $_.InTok) { $_.InTok } else { 'n/a' }) | $(if ($null -ne $_.OutTok) { $_.OutTok } else { 'n/a' }) | $(if ($null -ne $_.CacheTok) { $_.CacheTok } else { 'n/a' }) | $(if ($null -ne $_.Cost) { $_.Cost } else { 'n/a' }) |" }
$md += ''
$md += '| Agent | Tasks | Done | Check pass | Worker minutes | Worker tokens (in+out) |'
$md += '|---|---|---|---|---|---|'
foreach ($g in ($rows | Group-Object Agent)) {
  $tk = ($g.Group | Where-Object { $null -ne $_.InTok } | ForEach-Object { $_.InTok + $_.OutTok } | Measure-Object -Sum).Sum
  $md += "| $($g.Name) | $($g.Count) | $(@($g.Group | Where-Object Outcome -eq 'done').Count) | $(@($g.Group | Where-Object { $_.Check -like 'pass*' }).Count) | $([math]::Round(($g.Group | Measure-Object Minutes -Sum).Sum, 1)) | $(if ($tk) { $tk } else { 'n/a' }) |"
}
$md += ''
$md += "All of these tokens were spent on worker quotas, not on Claude. Worker minutes overlap because workers run in parallel."
if ($Out) { $md | Set-Content $Out -Encoding utf8; "Saved to $Out" }
$md
