<#
Where the OpenCode allowance went. Estimates from OpenCode's own prices and limits (https://opencode.ai/inference/go/v1/models).
  usage.ps1 [-Hours 5]   orchestrate workers in every project over the last N hours, per model and per task, with the
                         share of a Go 5-hour window each used; then all OpenCode use today (`opencode stats`), and any
                         usage limit a worker hit (with its reset time)
The exact allowance left is only on the Go page of the OpenCode console (it needs your login); these are estimates.
#>
param([double]$Hours = 5)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$plan = if ($cfg.oc_go_plan) { [string]$cfg.oc_go_plan } else { 'go' }
$cat = @{}; foreach ($m in @(Get-GoCatalog)) { $cat["opencode-go/$($m.id)"] = $m }
function Get-Share($model, $in, $cache, $out) {
  $m = $cat[$model]; if (-not $m -or -not (Test-GoPaid $model)) { return $null }
  $lim = [double]$m.go.monthly_usage.$plan; if ($lim -le 0) { return $null }
  (Get-GoCost $m $in $cache $out) / (0.2 * $lim)
}
function Format-Share($s) { if ($null -eq $s) { '-' } else { '{0:N1}%' -f (100 * $s) } }

"Orchestrate workers, last $Hours h (plan: $plan; set oc_go_plan to go-plus or go-teams if that's yours):"
$rows = @(Get-OcWorkerUsage $Hours)
if (-not $rows.Count) { '  none' }
else {
  ($rows | Sort-Object { - [double](Get-Share $_.Model $_.In $_.Cache $_.Out) } | Format-Table @{ n = 'model'; e = { $_.Model } },
    @{ n = 'steps'; e = { $_.Steps }; a = 'right' }, @{ n = 'tokens in'; e = { '{0:N0}' -f $_.In }; a = 'right' },
    @{ n = 'cache read'; e = { '{0:N0}' -f $_.Cache }; a = 'right' }, @{ n = 'out'; e = { '{0:N0}' -f $_.Out }; a = 'right' },
    @{ n = 'of a 5h window'; e = { Format-Share (Get-Share $_.Model $_.In $_.Cache $_.Out) }; a = 'right' },
    @{ n = 'tasks'; e = { ($_.Tasks.Keys | Sort-Object) -join ', ' } } -AutoSize | Out-String -Width 220).TrimEnd()
  $tot = Get-GoWindowShare $rows $plan
  if ($null -ne $tot) { "  Total: about $(Format-Share $tot) of a Go 5-hour window (at least: a retried task's earlier attempt is not counted)." }
}

''
'All OpenCode use today, per model (opencode stats: includes your own sessions, not just workers):'
$exe = X $cfg.oc_exe
if (-not ($exe -and (Test-Path $exe))) { $exe = Find-Exe @('opencode-cli', 'opencode') }
$st = $null
if ($exe) { try { $st = ((Invoke-OcCapture $exe @('stats', '--days', '0', '--models', '--json') 60) -join "`n") | ConvertFrom-Json } catch { } }
if (-not $st -or -not $st.models) { '  (not available: needs a newer OpenCode with `opencode stats`)' }
else {
  ($st.models | ForEach-Object {
      $id = "$($_.model.providerID)/$($_.model.id)"
      [pscustomobject]@{ model = $id; steps = $_.steps; in = [double]$_.tokens.input; cache = [double]$_.tokens.cache.read
        out = [double]$_.tokens.output + [double]$_.tokens.reasoning; share = (Get-Share $id ([double]$_.tokens.input) ([double]$_.tokens.cache.read) ([double]$_.tokens.output + [double]$_.tokens.reasoning)) }
    } | Sort-Object { - [double]$_.share } | Format-Table model, @{ n = 'steps'; e = { $_.steps }; a = 'right' },
    @{ n = 'tokens in'; e = { '{0:N0}' -f $_.in }; a = 'right' }, @{ n = 'cache read'; e = { '{0:N0}' -f $_.cache }; a = 'right' },
    @{ n = 'out'; e = { '{0:N0}' -f $_.out }; a = 'right' }, @{ n = 'of a 5h window'; e = { Format-Share $_.share }; a = 'right' } -AutoSize | Out-String -Width 200).TrimEnd()
}

''
$lim = Get-ActiveLimits
if ($lim.Count) {
  'Usage limits hit by workers (models on them are skipped until the reset):'
  foreach ($k in $lim.Keys) { "  {0,-38} resets {1}" -f $(if ($k -eq 'opencode-go') { 'OpenCode Go (every paid Go model)' } else { $k }), $lim[$k].ToString('ddd HH:mm') }
} else { 'No usage limit hit by workers is active.' }
'Exact allowance left: OpenCode console (https://opencode.ai/console), Go page. Cheapest Go models first: /orchestrate:models.'
