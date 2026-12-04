<#
Status of every task in this project.  -Watch refreshes every few seconds (a live dashboard for a terminal).
#>
param([string]$Root = (Get-Location).Path, [switch]$Watch, [int]$Every = 5)
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$orch = Get-OrchDir $Root
function Show {
  $rows = Get-AllTasks $orch $cfg | ForEach-Object {
    $chk = Join-Path $orch "results/$($_.Id).check"
    $c = if (Test-Path $chk) { ((Get-Content $chk) -join ' ') -creplace 'CHECK: (\w+).*SCOPE: (\w+).*', '$1/$2' } else { '' }
    $age = if ($_.Started) { [int]((Get-Date) - $_.Started).TotalMinutes } else { '' }
    [pscustomobject]@{ Task = $_.Id; Agent = $_.Agent; Model = $_.Model; State = $_.State; 'Age(m)' = $age
      'Idle(m)' = if ($_.State -in 'running', 'stalled', 'dead') { $_.IdleMin } else { '' }; 'Check/Scope' = $c
      Mode = (@($(if ($_.Meta.worktree) { 'worktree' }), $(if ($_.Meta.readonly) { 'read-only' })) | Where-Object { $_ }) -join ',' }
  }
  if ($rows) { $rows | Format-Table -AutoSize | Out-String -Width 200 } else { 'No tasks yet.' }
}
if (-not (Test-Path "$orch/tasks")) { 'No .orch/tasks in this project.'; return }
if (-not $Watch) { Show; return }
while ($true) { Clear-Host; "orchestrate status  $(Get-Date -Format 'HH:mm:ss')  (Ctrl+C to stop)"; Show; Start-Sleep $Every }
