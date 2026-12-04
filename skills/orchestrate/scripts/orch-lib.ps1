# Shared helpers: dot-source with  . "$PSScriptRoot\orch-lib.ps1"
$AgyStaleHours = 3   # an Antigravity task with no result after this long is treated as dead

function Get-Scope([string]$briefPath) {
  $line = Get-Content $briefPath | Where-Object { $_ -match '^\s*\**Scope:?\**\s*:?' } | Select-Object -First 1
  if (-not $line) { return @() }
  ($line -replace '^\s*\**Scope:?\**\s*:?', '') -split '[,;]' |
    ForEach-Object { ($_.Trim().Trim('`').Replace('\', '/') -replace '^\./', '').TrimEnd('/').ToLower() } | Where-Object { $_ }
}

# Tasks whose worker is still running (no result file yet and worker alive / not stale).
function Get-RunningTasks([string]$orch) {
  if (-not (Test-Path "$orch\tasks")) { return @() }
  Get-ChildItem "$orch\tasks" -Filter *.md | ForEach-Object {
    $id = $_.BaseName
    if (Test-Path "$orch\results\$id.md") { return }
    $agent = $null
    $pidf = "$orch\logs\$id.pid"; $agyf = "$orch\logs\$id.agy"
    if ((Test-Path $pidf) -and (Get-Process -Id (Get-Content $pidf) -ErrorAction SilentlyContinue)) { $agent = 'oc' }
    elseif ((Test-Path $agyf) -and ((Get-Date) - (Get-Item $agyf).LastWriteTime).TotalHours -lt $AgyStaleHours) { $agent = 'agy' }
    if ($agent) {
      [pscustomobject]@{ Id = $id; Agent = $agent; Since = (Get-Item $_.FullName).LastWriteTime.ToString('MM-dd HH:mm'); Scope = @(Get-Scope $_.FullName) }
    }
  }
}

function Test-ScopeOverlap([string[]]$a, [string[]]$b) {
  foreach ($x in $a) { foreach ($y in $b) {
    if ($x -eq $y -or $x.StartsWith("$y/") -or $y.StartsWith("$x/")) { return "$x <-> $y" }
  } }
  return $null
}
