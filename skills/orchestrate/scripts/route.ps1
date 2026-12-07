<#
Which worker did best on this kind of task? Reads the cross-project verify history
(~/.claude/orchestrate/history.jsonl, or env ORCH_HISTORY) written by verify.ps1.
  route.ps1 -Kind tests            table for one kind + a ROUTE line
  route.ps1 -Brief <id>            kind inferred from .orch/tasks/<id>.md (same rules as verify.ps1)
  route.ps1                        table for every kind
Pass % counts runs whose check was pass, out of runs that had a check (pass/fail/timeout); a re-verified
task counts once (its latest verification). ROUTE needs >= 3 checked runs; ranks by pass %, then avg minutes.
#>
param([string]$Kind, [string]$Brief, [string]$Root = (Get-Location).Path)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/kind.ps1"

if ($Brief) {
  $Root = (Resolve-Path $Root).Path
  $orch = Join-Path $Root '.orch'
  $bp = Join-Path $orch "tasks/$Brief.md"
  if (-not (Test-Path -LiteralPath $bp)) { throw "No brief at $bp" }
  $ro = $false; $snap = $null
  $mf = Join-Path $orch "logs/$Brief.meta.json"
  if (Test-Path -LiteralPath $mf) {
    try {
      $m = Get-Content -LiteralPath $mf -Raw | ConvertFrom-Json
      $ro = [bool]$m.readonly
      if ($m.PSObject.Properties['scope']) { $snap = @($m.scope | Where-Object { $_ }) }
    } catch { }
  }
  $Kind = Get-TaskKind $bp $snap $ro
}
if ($Kind) { $Kind = $Kind.ToLower() }

# ---- read history (bad lines skipped; latest record per project+id wins) ----
$hist = Get-HistoryPath
$latest = [ordered]@{}
if (Test-Path -LiteralPath $hist) {
  foreach ($l in [IO.File]::ReadAllLines($hist)) {
    if (-not $l.Trim()) { continue }
    try { $r = $l | ConvertFrom-Json } catch { continue }
    if (-not $r -or -not $r.agent) { continue }
    $latest["$($r.project)|$($r.id)"] = $r
  }
}
$recs = @($latest.Values)
if ($Kind) { $recs = @($recs | Where-Object { "$($_.kind)" -eq $Kind }) }

function Get-Stats($group) {
  $rs = @($group)
  $checked = @($rs | Where-Object { $_.check -in 'pass', 'fail', 'timeout' })
  $pass = @($checked | Where-Object { $_.check -eq 'pass' }).Count
  $mins = @($rs | Where-Object { $null -ne $_.minutes -and "$($_.minutes)" -ne '' } | ForEach-Object { [double]$_.minutes })
  $model = "$($rs[0].model)"
  [pscustomobject]@{
    kind    = "$($rs[0].kind)"
    agent   = "$($rs[0].agent)"
    model   = $(if ($model) { $model } else { '(agent default)' })
    runs    = $rs.Count
    checked = $checked.Count
    pass    = $(if ($checked.Count) { [math]::Round(100.0 * $pass / $checked.Count) } else { $null })
    avgmin  = $(if ($mins.Count) { [math]::Round(($mins | Measure-Object -Average).Average, 1) } else { $null })
  }
}

$label = if ($Kind) { $Kind } else { 'any kind' }
if (-not $recs.Count) {
  "ROUTE: no history for $label; use references/routing.md"
  return
}

$stats = @($recs | Group-Object { "$($_.kind)|$($_.agent)|$($_.model)" } | ForEach-Object { Get-Stats $_.Group })
$sorted = @($stats | Sort-Object @{ e = { $_.kind } }, @{ e = { if ($null -eq $_.pass) { -1 } else { $_.pass } }; Descending = $true },
  @{ e = { if ($null -eq $_.avgmin) { [double]::MaxValue } else { $_.avgmin } } })
"History: $hist"
($sorted | Format-Table kind, agent, model, runs, checked,
  @{ n = 'pass %'; e = { if ($null -eq $_.pass) { '-' } else { "$($_.pass)%" } }; a = 'right' },
  @{ n = 'avg min'; e = { if ($null -eq $_.avgmin) { '-' } else { $_.avgmin } }; a = 'right' } -AutoSize | Out-String).TrimEnd()

if (-not $Kind) { 'ROUTE: pass -Kind <kind> or -Brief <id> for a recommendation'; return }
$best = $sorted | Where-Object { $_.checked -ge 3 } | Select-Object -First 1
if ($best) {
  $mdl = if ($best.model -and $best.model -ne '(agent default)') { " -Model $($best.model)" } else { '' }
  $avg = if ($null -eq $best.avgmin) { '?' } else { $best.avgmin }
  "ROUTE: $($best.agent)$mdl  (pass $($best.pass)%, n=$($best.checked), avg $avg min)"
} else {
  "ROUTE: no history for $Kind; use references/routing.md"
}
