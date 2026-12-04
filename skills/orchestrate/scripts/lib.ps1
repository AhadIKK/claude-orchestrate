# Shared helpers for the orchestrate scripts. Dot-source:  . "$PSScriptRoot/lib.ps1"
# Works on Windows PowerShell 5.1 and PowerShell 7 (pwsh). Paths use forward slashes on purpose.
Set-StrictMode -Off
$script:OnWindows = ($env:OS -eq 'Windows_NT')
$script:SkillDir  = Split-Path $PSScriptRoot -Parent
$script:PsExe     = (Get-Process -Id $PID).Path

function X([string]$p) {   # expand %VAR% and a leading ~
  if (-not $p) { return $p }
  $p = [Environment]::ExpandEnvironmentVariables($p)
  if ($p -match '^~[\\/]') { $p = Join-Path $HOME $p.Substring(2) }
  return $p
}

function Get-OrchConfig {
  $cfg = Get-Content "$script:SkillDir/config.json" -Raw | ConvertFrom-Json
  $user = Join-Path $HOME '.claude/orchestrate.config.json'      # survives plugin updates
  if (Test-Path $user) {
    $u = Get-Content $user -Raw | ConvertFrom-Json
    foreach ($p in $u.PSObject.Properties) {
      if ($p.Name -eq 'agents') {
        foreach ($a in $p.Value.PSObject.Properties) {
          $base = $cfg.agents.($a.Name)
          if ($base) { foreach ($k in $a.Value.PSObject.Properties) { $base | Add-Member $k.Name $k.Value -Force } }
          else { $cfg.agents | Add-Member $a.Name $a.Value -Force }
        }
      } else { $cfg | Add-Member $p.Name $p.Value -Force }
    }
  }
  return $cfg
}

function Get-OrchDir([string]$Root) { Join-Path (Resolve-Path $Root).Path '.orch' }

function Initialize-Orch([string]$orch) {
  foreach ($d in 'tasks', 'results', 'logs') { New-Item -ItemType Directory -Force (Join-Path $orch $d) | Out-Null }
  foreach ($f in 'board.md', 'messages.md') {
    $p = Join-Path $orch $f; if (-not (Test-Path $p)) { Set-Content $p "# $f`n" -Encoding utf8 }
  }
  $h = Join-Path $orch 'HANDOFF.md'
  if (-not (Test-Path $h)) { Copy-Item "$script:SkillDir/handoff-template.md" $h }
}

function Write-Event([string]$orch, [hashtable]$e) {
  $e['t'] = (Get-Date).ToString('o')
  Add-Content (Join-Path $orch 'events.jsonl') ($e | ConvertTo-Json -Compress) -Encoding utf8
}

function Get-Meta([string]$orch, [string]$id) {
  $f = Join-Path $orch "logs/$id.meta.json"
  if (Test-Path $f) { Get-Content $f -Raw | ConvertFrom-Json }
}
function Save-Meta([string]$orch, $meta) {
  $meta | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $orch "logs/$($meta.id).meta.json") -Encoding utf8
}

function ConvertTo-RelPath([string]$p) {
  ($p.Trim().Trim('`', '"', "'").Replace('\', '/') -replace '^\./', '').TrimEnd('/').ToLower()
}

function Get-BriefField([string]$brief, [string]$name) {
  if (-not (Test-Path $brief)) { return $null }
  $line = Get-Content $brief | Where-Object { $_ -match "^\s*\**$name\**\s*:" } | Select-Object -First 1
  if ($line) { ($line -replace "^\s*\**$name\**\s*:\s*\**", '').Trim() }
}

function Get-Scope([string]$brief) {
  $v = Get-BriefField $brief 'Scope'
  if (-not $v) { return @() }
  if ($v -match 'read-only|readonly|none') { return @('(read-only)') }
  $v -split '[,;]' | ForEach-Object { ConvertTo-RelPath $_ } | Where-Object { $_ }
}

function Test-InScope([string]$file, [string[]]$scope) {
  $f = ConvertTo-RelPath $file
  foreach ($s in $scope) { if ($f -eq $s -or $f.StartsWith("$s/")) { return $true } }
  return $false
}

function Test-ScopeOverlap([string[]]$a, [string[]]$b) {
  foreach ($x in $a) { foreach ($y in $b) {
    if ($x -eq '(read-only)' -or $y -eq '(read-only)') { continue }
    if ($x -eq $y -or $x.StartsWith("$y/") -or $y.StartsWith("$x/")) { return "$x <-> $y" }
  } }
  return $null
}

function Test-ProcessAlive($procId) { $procId -and (Get-Process -Id $procId -ErrorAction SilentlyContinue) }

# Last time the worker showed signs of life (log growth or Antigravity conversation DB writes).
function Get-LastActivity([string]$orch, $meta, $cfg) {
  $times = @([datetime]$meta.started)
  $log = Join-Path $orch "logs/$($meta.id).log"
  if (Test-Path $log) { $times += (Get-Item $log).LastWriteTime }
  if ($meta.conv) {
    Get-ChildItem (X $cfg.agy_conv_dir) -Filter "$($meta.conv).db*" -ErrorAction SilentlyContinue |
      ForEach-Object { $times += $_.LastWriteTime }
  }
  ($times | Measure-Object -Maximum).Maximum
}

# State of one task: pending | running | stalled | dead | done | blocked | failed | cancelled
function Get-TaskState([string]$orch, [string]$id, $cfg) {
  $res = Join-Path $orch "results/$id.md"
  $meta = Get-Meta $orch $id
  $o = [ordered]@{ Id = $id; State = 'pending'; Agent = ''; Model = ''; Started = $null; IdleMin = 0; Meta = $meta }
  if ($meta) { $o.Agent = $meta.agent; $o.Model = $meta.model; $o.Started = [datetime]$meta.started }
  if (Test-Path (Join-Path $orch "logs/$id.cancelled")) { $o.State = 'cancelled'; return [pscustomobject]$o }
  if (Test-Path $res) {
    $st = (Get-Content $res -TotalCount 3 | Where-Object { $_ -match '^STATUS:' } | Select-Object -First 1) -replace '^STATUS:\s*', ''
    $o.State = if ($st -match '^(done|blocked|failed|cancelled)') { $Matches[1] } else { 'done' }
    return [pscustomobject]$o
  }
  if (-not $meta) { return [pscustomobject]$o }
  $idle = ((Get-Date) - (Get-LastActivity $orch $meta $cfg)).TotalMinutes
  $o.IdleMin = [int]$idle
  if ($meta.pid) {
    $o.State = if (-not (Test-ProcessAlive $meta.pid)) { 'dead' } elseif ($idle -ge $cfg.stall_minutes) { 'stalled' } else { 'running' }
  } else {
    $o.State = if ($idle -ge $cfg.dead_minutes) { 'dead' } elseif ($idle -ge $cfg.stall_minutes) { 'stalled' } else { 'running' }
  }
  [pscustomobject]$o
}

function Get-AllTasks([string]$orch, $cfg) {
  if (-not (Test-Path "$orch/tasks")) { return @() }
  Get-ChildItem "$orch/tasks" -Filter *.md | Sort-Object LastWriteTime | ForEach-Object { Get-TaskState $orch $_.BaseName $cfg }
}

# Tasks that still hold their scope in the shared working tree (worktree tasks never do).
function Get-ActiveTasks([string]$orch, $cfg) {
  Get-AllTasks $orch $cfg | Where-Object { $_.State -in 'running', 'stalled' -and -not $_.Meta.worktree } |
    ForEach-Object { $_ | Add-Member Scope @(Get-Scope (Join-Path $orch "tasks/$($_.Id).md")) -PassThru }
}

# Readable tail of a worker log: JSON event lines (OpenCode --format json) are reduced to their text.
function Get-LogTail([string]$log, [int]$n = 6) {
  if (-not (Test-Path $log)) { return @('(no log)') }
  $lines = Get-Content $log -Tail 200 | ForEach-Object {
    $l = $_ -replace '\x1b\[[0-9;]*[A-Za-z]', ''
    if ($l -match '^\s*\{') {
      try {
        $j = $l | ConvertFrom-Json
        if ($j.part.text) { ($j.part.text -split "`n")[-1] }
        elseif ($j.error) { "ERROR: " + ($j.error | ConvertTo-Json -Compress -Depth 3) }
        elseif ($j.part.state.error) { "TOOL ERROR: $($j.part.state.error)" }
      } catch { $l }
    } else { $l }
  } | Where-Object { $_ -and $_.Trim() }
  $lines | Select-Object -Last $n | ForEach-Object { if ($_.Length -gt 200) { $_.Substring(0, 200) + '...' } else { $_ } }
}

# Sum token usage from an OpenCode JSON log.
function Get-LogTokens([string]$log) {
  $t = [ordered]@{ input = 0; output = 0; cache_read = 0; cost = 0.0; found = $false }
  if (-not (Test-Path $log)) { return [pscustomobject]$t }
  foreach ($l in (Get-Content $log)) {
    if ($l -notmatch '"step_finish"') { continue }
    try {
      $p = ($l | ConvertFrom-Json).part
      $t.input += [int]$p.tokens.input; $t.output += [int]$p.tokens.output + [int]$p.tokens.reasoning
      $t.cache_read += [int]$p.tokens.cache.read; $t.cost += [double]$p.cost; $t.found = $true
    } catch {}
  }
  [pscustomobject]$t
}

# Connect to Antigravity's local agent API. Returns @{ Exe; Pre } to call as: & $c.Exe @($c.Pre) <command> ...
function Connect-Agy($cfg, [switch]$NoStart) {
  $daemon = X $cfg.agy_daemon_dir
  $getHub = {
    Get-ChildItem $daemon -Filter 'hub_*.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | ForEach-Object {
      $j = Get-Content $_.FullName -Raw | ConvertFrom-Json
      if (Get-Process -Id $j.pid -ErrorAction SilentlyContinue) { $j }
    } | Select-Object -First 1
  }
  $hub = & $getHub
  if (-not $hub) {
    if ($NoStart) { throw 'Antigravity is not running.' }
    $app = X $cfg.agy_app
    if (Test-Path $app) { Start-Process $app | Out-Null }
    for ($i = 0; $i -lt 45 -and -not $hub; $i++) { Start-Sleep 2; $hub = & $getHub }
    if (-not $hub) { throw 'Antigravity is not running and did not start. Open it once and sign in (run doctor.ps1).' }
  }
  $env:ANTIGRAVITY_LS_ADDRESS = "127.0.0.1:$($hub.httpPort)"
  $env:ANTIGRAVITY_CSRF_TOKEN = $hub.csrfToken
  $ls = X $cfg.agy_ls
  if (Test-Path $ls) { return @{ Exe = $ls; Pre = @('agentapi') } }
  $w = Get-ChildItem (X '~/.gemini/antigravity/bin') -Filter 'agentapi*' -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
  if ($w) { return @{ Exe = $w; Pre = @() } }
  throw 'Antigravity agentapi not found. Set agy_ls in ~/.claude/orchestrate.config.json.'
}

# Files changed in a directory since a time (git-aware; respects .gitignore and the ignore list).
function Get-ChangedFiles([string]$dir, [datetime]$since, $cfg, [switch]$AllGitChanges) {
  $ign = @($cfg.ignore)
  if (Test-GitRepo $dir) {
    $paths = git -C $dir status --porcelain -uall 2>$null | ForEach-Object {
      $p = $_.Substring(3); if ($p -match ' -> ') { $p = ($p -split ' -> ')[1] }; $p.Trim('"')
    }
  } else {
    $paths = Get-ChildItem $dir -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 20000 | ForEach-Object {
      $_.FullName.Substring($dir.Length).TrimStart('\', '/')
    }
  }
  foreach ($p in $paths) {
    $rel = $p.Replace('\', '/')
    if ($ign | Where-Object { $rel -eq $_ -or $rel.StartsWith("$_/") -or $rel -match "(^|/)$([regex]::Escape($_))/" }) { continue }
    $full = Join-Path $dir $rel
    if ($AllGitChanges -or -not (Test-Path $full) -or (Get-Item $full -Force).LastWriteTime -ge $since) { $rel }
  }
}

function Test-GitRepo([string]$dir) {
  $null = git -C $dir rev-parse --is-inside-work-tree 2>$null; $LASTEXITCODE -eq 0
}
