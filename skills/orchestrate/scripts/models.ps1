<#
Show and switch the models workers use. Changes go to your own config (~/.claude/orchestrate.config.json, env
ORCH_USER_CONFIG), which survives plugin updates; every other key in it is kept.
  (no options)          show what each worker uses now, and the OpenCode models this account can use (free / Go / other)
  -Use free             OpenCode back to the plugin's free defaults (removes your oc_model/oc_model_cheap/oc_fallback)
  -Use go               OpenCode on the Go plan models (oc_go_models in the plugin config); refused without Go access
  -Model <id>           OpenCode model for normal tasks     -Cheap <id>   for -Model cheap     -Fallback <id>  retry model
  -Agy <tier|id>        Antigravity model (flash_lite, flash, pro, or a catalog id)            -AgyCheap <tier|id>
  -Refresh              re-read `opencode models` instead of the one-hour cache
  -Test [-Only ids]     send each free model (or the given ids) a one-word prompt: which answer, and how fast
  -Test -Save           also save the working ones, fastest first, as oc_free_models (dispatch's fallback order)
OpenCode ids are checked against `opencode models`; one this account can't use is refused.
#>
param([ValidateSet('', 'free', 'go')][string]$Use = '', [string]$Model = '', [string]$Cheap = '', [string]$Fallback = '',
  [string]$Agy = '', [string]$AgyCheap = '', [switch]$Refresh, [switch]$Test, [string[]]$Only = @(), [switch]$Save, [int]$TestTimeoutSec = 60)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/lib.ps1"
$userFile = if ($env:ORCH_USER_CONFIG) { $env:ORCH_USER_CONFIG } else { Join-Path $HOME '.claude/orchestrate.config.json' }
$defaults = Get-Content "$script:SkillDir/config.json" -Raw | ConvertFrom-Json

if ($Refresh) { Remove-Item (Join-Path (Split-Path (Get-ProjectsFile) -Parent) 'opencode-models.txt') -ErrorAction SilentlyContinue; $null = Get-GoCatalog -Refresh }
$cfg = Get-OrchConfig
$oc = X $cfg.oc_exe
if (-not ($oc -and (Test-Path $oc))) { $oc = Find-Exe @('opencode-cli', 'opencode') }
$avail = if ($oc) { @(Get-OcModels $oc) } else { @() }
$hasGo = [bool]($avail | Where-Object { $_ -like 'opencode-go/*' })

# ---------------- test ----------------
# Send every free model (or -Only ids) a one-word prompt, 4 at a time, and list which answer and how fast.
# -Save writes the working ones, fastest first, as oc_free_models in your config: the order dispatch falls back in.
if ($Test) {
  if (-not $oc) { throw 'OpenCode CLI not found.' }
  if (-not $avail.Count) { throw "Couldn't read 'opencode models' (offline, or not signed in)." }
  $ids = if ($Only) { @($Only) } else { @($avail | Where-Object { $_ -match '^opencode/.+-free$' }) }
  if (-not $ids.Count) { throw 'No free OpenCode models on this account to test.' }
  "Testing $($ids.Count) model(s), up to $TestTimeoutSec s each, 4 at a time..."
  $prompt = 'Reply with exactly one word: PONG'
  $todo = New-Object System.Collections.Queue; $ids | ForEach-Object { $todo.Enqueue($_) }
  $running = @(); $results = @()
  while ($todo.Count -or $running.Count) {
    while ($todo.Count -and $running.Count -lt 4) {
      $m = $todo.Dequeue(); $out = [IO.Path]::GetTempFileName()
      # through cmd, without handle inheritance (see Invoke-OcCapture): a server OpenCode starts can't hold anything open
      $p = if ($script:OnWindows) {
        Start-Process $env:ComSpec -ArgumentList ('/d /s /c ""' + $oc + '" run -m ' + $m + ' "' + $prompt + '" >"' + $out + '" 2>&1"') -WindowStyle Hidden -PassThru
      } else { Start-Process $oc -ArgumentList @('run', '-m', $m, $prompt) -RedirectStandardOutput $out -PassThru }
      $running += [pscustomobject]@{ Model = $m; P = $p; Out = $out; Sw = [Diagnostics.Stopwatch]::StartNew() }
    }
    Start-Sleep -Milliseconds 250
    foreach ($r in @($running)) {
      $done = $r.P.HasExited; $late = $r.Sw.Elapsed.TotalSeconds -ge $TestTimeoutSec
      if (-not ($done -or $late)) { continue }
      $r.Sw.Stop()
      if (-not $done) { try { & taskkill /PID $r.P.Id /T /F 2>&1 | Out-Null } catch { } }
      $text = (Get-Content $r.Out -Raw -ErrorAction SilentlyContinue) -replace '\x1b\[[0-9;]*[A-Za-z]', ''
      Remove-Item $r.Out -Force -ErrorAction SilentlyContinue
      $ok = $done -and $text -match 'PONG'
      $why = if (-not $done) { "no answer in $TestTimeoutSec s" } elseif ($ok) { '' } else {
        $l = @("$text" -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^>' }) | Select-Object -Last 1
        if ($l) { if ($l.Length -gt 120) { $l.Substring(0, 120) + '...' } else { $l } } else { 'empty answer' } }
      $results += [pscustomobject]@{ Model = $r.Model; Ok = $ok; Sec = [math]::Round($r.Sw.Elapsed.TotalSeconds, 1); Why = $why }
      $running = @($running | Where-Object { $_ -ne $r })
    }
  }
  $good = @($results | Where-Object Ok | Sort-Object Sec); $bad = @($results | Where-Object { -not $_.Ok })
  ''
  "Working ($($good.Count) of $($results.Count)), fastest first:"
  $good | ForEach-Object { '  {0,-40} {1,5}s' -f $_.Model, $_.Sec }
  if ($bad.Count) { "Not working ($($bad.Count)):"; $bad | ForEach-Object { '  {0,-40} {1}' -f $_.Model, $_.Why } }
  ''
  'One short prompt measures speed and availability, not coding quality.'
  if ($Save -and $good.Count) { $changes = [ordered]@{ oc_free_models = @($good | ForEach-Object Model) } }
  elseif ($good.Count) { 'Run with -Save to make this the order dispatch falls back through (oc_free_models).' }
  if (-not $Save) { return }
}

# ---------------- switch ----------------
if (-not $changes) { $changes = [ordered]@{} }   # key -> value ($null = remove: inherit the plugin default)
function Assert-Usable([string]$id, [string]$what) {
  if (-not $avail.Count) { Write-Warning "can't read 'opencode models' (offline?): setting $what to '$id' unchecked"; return }
  if ($avail -notcontains $id) {
    $hint = if ($id -like 'opencode-go/*') { ' Go models need the paid OpenCode Go plan.' } else { '' }
    throw "'$id' is not in 'opencode models' for this account.$hint Run this script without options to see what you can use."
  }
}
if ($Use -eq 'free') { foreach ($k in 'oc_model', 'oc_model_cheap', 'oc_fallback') { $changes[$k] = $null } }
if ($Use -eq 'go') {
  if ($avail.Count -and -not $hasGo) { throw "This account has no OpenCode Go models ('opencode models' lists none). Subscribe to Go and sign in (opencode auth login), or stay on the free models." }
  $g = $defaults.oc_go_models
  foreach ($p in @(@('oc_model', $g.model), @('oc_model_cheap', $g.cheap), @('oc_fallback', $g.fallback))) {
    if ($p[1]) { Assert-Usable $p[1] $p[0]; $changes[$p[0]] = $p[1] }
  }
}
if ($Model) { Assert-Usable $Model 'oc_model'; $changes['oc_model'] = $Model }
if ($Cheap) { Assert-Usable $Cheap 'oc_model_cheap'; $changes['oc_model_cheap'] = $Cheap }
if ($Fallback) { Assert-Usable $Fallback 'oc_fallback'; $changes['oc_fallback'] = $Fallback }
if ($Agy) { $changes['agy_model'] = $Agy }
if ($AgyCheap) { $changes['agy_model_cheap'] = $AgyCheap }

if ($changes.Count) {
  $u = if (Test-Path $userFile) { Get-Content $userFile -Raw | ConvertFrom-Json } else { [pscustomobject]@{} }
  if (-not $u) { $u = [pscustomobject]@{} }
  foreach ($k in $changes.Keys) {
    if ($null -eq $changes[$k]) { if ($u.PSObject.Properties[$k]) { $u.PSObject.Properties.Remove($k) } }
    else { $u | Add-Member $k $changes[$k] -Force }
  }
  $dir = Split-Path $userFile -Parent
  if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
  $tmp = "$userFile.$PID.tmp"
  [IO.File]::WriteAllText($tmp, ($u | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
  if (Test-Path $userFile) { [IO.File]::Replace($tmp, $userFile, [NullString]::Value) } else { [IO.File]::Move($tmp, $userFile) }
  foreach ($k in $changes.Keys) { if ($null -eq $changes[$k]) { "SET $k = (plugin default)" } else { "SET $k = $($changes[$k])" } }
  "SAVED $userFile"
  ''
  $cfg = Get-OrchConfig
}

# ---------------- show ----------------
$userKeys = if (Test-Path $userFile) { @((Get-Content $userFile -Raw | ConvertFrom-Json).PSObject.Properties.Name) } else { @() }
function Show([string]$label, [string]$key, [string]$value, [switch]$Check) {
  $src = if ($userKeys -contains $key) { 'your config' } else { 'plugin default' }
  $v = if ($value) { $value } else { '(agent default)' }
  $flag = if ($Check -and $value -and $avail.Count -and $avail -notcontains $value) { '   << not available to this account: a free model runs instead' } else { '' }
  '  {0,-14} {1,-38} [{2}]{3}' -f $label, $v, $src, $flag
}
'Workers use now:'
'OpenCode'
Show 'normal' 'oc_model' $cfg.oc_model -Check
Show 'cheap' 'oc_model_cheap' $cfg.oc_model_cheap -Check
Show 'retry' 'oc_fallback' $cfg.oc_fallback -Check
'Antigravity'
Show 'normal' 'agy_model' $cfg.agy_model
Show 'cheap' 'agy_model_cheap' $cfg.agy_model_cheap
if ($cfg.agents.claude) { 'Claude CLI'; Show 'normal' 'agents' $cfg.agents.claude.model; Show 'cheap' 'agents' $cfg.agents.claude.model_cheap }
''
if (-not $oc) { 'OpenCode CLI not found: install OpenCode to list its models.' }
elseif (-not $avail.Count) { "Couldn't read 'opencode models' (offline, or not signed in: opencode auth login)." }
else {
  $free = @($avail | Where-Object { $_ -match '^opencode/.+-free$' })
  $zen = @($avail | Where-Object { $_ -match '^opencode/' -and $_ -notmatch '-free$' })
  $go = @($avail | Where-Object { $_ -like 'opencode-go/*' })
  $other = @($avail | Where-Object { $_ -notmatch '^opencode(-go)?/' })
  "OpenCode models this account can use ($($avail.Count)):"
  "  Free (no plan needed): $($free.Count)"
  $free | ForEach-Object { "    $_" }
  if ($zen.Count) { "  OpenCode Zen, not marked free (may be billed per use): $($zen.Count)"; $zen | ForEach-Object { "    $_" } }
  if ($go.Count) {
    "  Go plan (paid): $($go.Count), cheapest first (all Go models share one allowance; OpenCode's prices, refreshed daily):"
    $plan = if ($cfg.oc_go_plan) { $cfg.oc_go_plan } else { 'go' }
    $rk = @(Get-GoRanking $plan | Where-Object { $go -contains $_.Id })
    $mine = @($cfg.oc_model, $cfg.oc_model_cheap) + @($cfg.oc_fallback)
    if ($rk.Count) {
      '    {0,-38} {1,14}  {2}' -f 'model', 'steps per 5 h', ''
      foreach ($r in $rk) {
        $n = if ($r.Free) { 'free' } else { '~{0:N0}' -f $r.StepsPer5h }
        $tag = @(); if ($mine -contains $r.Id) { $tag += 'in use' }; if ($r.Multiplier -gt 1) { $tag += "$($r.Multiplier)x right now (peak hours)" }
        '    {0,-38} {1,14}  {2}' -f $r.Id, $n, ($tag -join ', ')
      }
      $rest = @($go | Where-Object { @($rk.Id) -notcontains $_ }); $rest | ForEach-Object { "    $_" }
      '    (a step = one model call of a typical worker; a 5-hour window is 20% of the monthly allowance)'
    } else { $go | ForEach-Object { "    $_" } }
  } else { '  Go plan (paid): none on this account' }
  if ($other.Count) { "  Other providers you signed in to: $($other.Count)"; $other | ForEach-Object { "    $_" } }
}
''
'Switch: models.ps1 -Use free | -Use go | -Model <id> [-Cheap <id>] [-Fallback <id>] | -Agy <tier> [-AgyCheap <tier>]'
