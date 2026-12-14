<#
Show and switch the models workers use. Changes go to your own config (~/.claude/orchestrate.config.json, env
ORCH_USER_CONFIG), which survives plugin updates; every other key in it is kept.
  (no options)          show what each worker uses now, and the OpenCode models this account can use (free / Go / other)
  -Use free             OpenCode back to the plugin's free defaults (removes your oc_model/oc_model_cheap/oc_fallback)
  -Use go               OpenCode on the Go plan models (oc_go_models in the plugin config); refused without Go access
  -Model <id>           OpenCode model for normal tasks     -Cheap <id>   for -Model cheap     -Fallback <id>  retry model
  -Agy <tier|id>        Antigravity model (flash_lite, flash, pro, or a catalog id)            -AgyCheap <tier|id>
  -Refresh              re-read `opencode models` instead of the one-hour cache
OpenCode ids are checked against `opencode models`; one this account can't use is refused.
#>
param([ValidateSet('', 'free', 'go')][string]$Use = '', [string]$Model = '', [string]$Cheap = '', [string]$Fallback = '',
  [string]$Agy = '', [string]$AgyCheap = '', [switch]$Refresh)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/lib.ps1"
$userFile = if ($env:ORCH_USER_CONFIG) { $env:ORCH_USER_CONFIG } else { Join-Path $HOME '.claude/orchestrate.config.json' }
$defaults = Get-Content "$script:SkillDir/config.json" -Raw | ConvertFrom-Json

if ($Refresh) { Remove-Item (Join-Path (Split-Path (Get-ProjectsFile) -Parent) 'opencode-models.txt') -ErrorAction SilentlyContinue }
$cfg = Get-OrchConfig
$oc = X $cfg.oc_exe
if (-not ($oc -and (Test-Path $oc))) { $oc = Find-Exe @('opencode-cli', 'opencode') }
$avail = if ($oc) { @(Get-OcModels $oc) } else { @() }
$hasGo = [bool]($avail | Where-Object { $_ -like 'opencode-go/*' })

# ---------------- switch ----------------
$changes = [ordered]@{}   # key -> value ($null = remove: inherit the plugin default)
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
  if ($go.Count) { "  Go plan (paid): $($go.Count)"; $go | ForEach-Object { "    $_" } } else { '  Go plan (paid): none on this account' }
  if ($other.Count) { "  Other providers you signed in to: $($other.Count)"; $other | ForEach-Object { "    $_" } }
}
''
'Switch: models.ps1 -Use free | -Use go | -Model <id> [-Cheap <id>] [-Fallback <id>] | -Agy <tier> [-AgyCheap <tier>]'
