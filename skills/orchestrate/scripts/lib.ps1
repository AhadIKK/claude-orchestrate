# Shared helpers for the orchestrate scripts. Dot-source:  . "$PSScriptRoot/lib.ps1"
# Works on Windows PowerShell 5.1 and PowerShell 7 (pwsh). Paths use forward slashes on purpose.
Set-StrictMode -Off
$script:OnWindows = ($env:OS -eq 'Windows_NT')
$script:SkillDir  = Split-Path $PSScriptRoot -Parent
$script:PsExe     = (Get-Process -Id $PID).Path
$script:GitExe    = (Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
$script:GitErr    = @()
$script:ChangedFilesError = $null

# Wraps git so its stderr (e.g. "LF will be replaced by CRLF" warnings) never becomes a terminating error
# under $ErrorActionPreference = 'Stop' in Windows PowerShell 5.1. stdout is returned; stderr lines go to
# $script:GitErr; $LASTEXITCODE is git's exit code.
function git {
  if (-not $script:GitExe) { throw 'git is not installed or not on PATH.' }
  $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $prevEnc = $null
  try { $prevEnc = [Console]::OutputEncoding; [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
  $err = New-Object System.Collections.Generic.List[string]
  try {
    & $script:GitExe @args 2>&1 | ForEach-Object {
      if ($_ -is [System.Management.Automation.ErrorRecord]) { $err.Add("$_") } else { $_ }
    }
  } finally {
    $ErrorActionPreference = $eap
    $script:GitErr = @($err)
    if ($prevEnc) { try { [Console]::OutputEncoding = $prevEnc } catch {} }
  }
}

function Find-Exe([string[]]$Names) {   # PATH first, then common per-user install folders not always on PATH
  foreach ($n in $Names) {
    if (-not $n) { continue }
    $c = Get-Command (X $n) -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
  }
  $dirs = @("$HOME/.local/bin", "$HOME/bin", "$HOME/.npm-global/bin", "$HOME/.bun/bin")
  if ($env:APPDATA) { $dirs += "$env:APPDATA/npm" }
  $exts = if ($script:OnWindows) { '.exe', '.cmd', '.bat' } else { '' }
  foreach ($n in $Names) { foreach ($d in $dirs) { foreach ($e in $exts) {
    if ($n -and -not [IO.Path]::IsPathRooted($n)) { $p = Join-Path $d "$n$e"; if (Test-Path $p -PathType Leaf) { return $p } }
  } } }
  return $null
}

function X([string]$p) {   # expand %VAR% and a leading ~
  if (-not $p) { return $p }
  $p = [Environment]::ExpandEnvironmentVariables($p)
  if ($p -match '^~[\\/]') { $p = Join-Path $HOME $p.Substring(2) }
  return $p
}

function Get-OrchConfig {
  $cfg = Get-Content "$script:SkillDir/config.json" -Raw | ConvertFrom-Json
  $user = if ($env:ORCH_USER_CONFIG) { $env:ORCH_USER_CONFIG } else { Join-Path $HOME '.claude/orchestrate.config.json' }   # survives plugin updates; tests point ORCH_USER_CONFIG elsewhere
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
    $p = Join-Path $orch $f
    if (-not (Test-Path $p)) {
      # parallel first dispatches race here: CreateNew lets exactly one of them create the file
      try { $s = [IO.File]::Open($p, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write); $b = [Text.Encoding]::UTF8.GetBytes("# $f`n"); $s.Write($b, 0, $b.Length); $s.Dispose() } catch { }
    }
  }
  $h = Join-Path $orch 'HANDOFF.md'
  if (-not (Test-Path $h)) { try { Copy-Item "$script:SkillDir/handoff-template.md" $h -ErrorAction Stop } catch { } }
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
  # atomic: write a temp file, then swap it in, so a concurrent reader never sees a half-written or empty meta
  $f = Join-Path $orch "logs/$($meta.id).meta.json"
  $tmp = "$f.$PID.tmp"
  $meta | ConvertTo-Json -Depth 5 | Set-Content $tmp -Encoding utf8
  for ($i = 0; $i -lt 20; $i++) {
    try { if (Test-Path $f) { [IO.File]::Replace($tmp, $f, [NullString]::Value) } else { [IO.File]::Move($tmp, $f) }; return }
    catch { Start-Sleep -Milliseconds 50 }
  }
  Move-Item $tmp $f -Force
}

function ConvertTo-RelPath([string]$p) {
  ($p.Trim().Trim('`', '"', "'").Replace('\', '/') -replace '^\./', '').TrimEnd('/').ToLower()
}

function Get-BriefField([string]$brief, [string]$name) {
  if (-not (Test-Path $brief)) { return $null }
  $line = Get-Content $brief | Where-Object { $_ -match "^\s*\**$name\**\s*:" } | Select-Object -First 1
  if ($line) { ($line -replace "^\s*\**$name\**\s*:\s*\**", '').Trim() }
}

# A field from the brief body only (above the Worker contract dispatch appends), e.g. Agent:, Model:.
function Get-BriefBodyField([string]$brief, [string]$name) {
  if (-not (Test-Path $brief)) { return $null }
  $body = ((Get-Content $brief -Raw) -split "`r?`n---`r?`n## Worker contract", 2)[0]
  $line = @($body -split "`r?`n") | Where-Object { $_ -match "^\s*\**$name\**\s*:" } | Select-Object -First 1
  if ($line) { (($line -replace "^\s*\**$name\**\s*:\s*\**", '') -replace '\*+\s*$', '').Trim().Trim('`', '"', "'").Trim() }
}
# "Model:" line: cheap | <model id>; empty, "default" or "auto" mean the agent's configured model.
function Get-BriefModel([string]$brief) {
  $m = Get-BriefBodyField $brief 'Model'
  if ($m -and $m -notmatch '^(default|auto|none)$') { $m } else { '' }
}
function Get-KnownAgents($cfg) { @('oc', 'agy') + @($cfg.agents.PSObject.Properties.Name) }
function Get-BodyField([string[]]$lines, [string]$name) {
  $line = $lines | Where-Object { $_ -match "^\s*\**$name\**\s*:" } | Select-Object -First 1
  if ($line) { ($line -replace "^\s*\**$name\**\s*:\s*\**", '').Trim() }
}

function Get-BriefLintProblems([string]$bodyText, [bool]$isReadOnly) {
  $problems = New-Object System.Collections.Generic.List[string]
  $lines = @($bodyText -split "`r?`n")

  if (-not (Get-BodyField $lines 'Goal')) {
    $problems.Add('no Goal: line')
  }

  $dw = Get-BodyField $lines 'Done[- ]when'
  if ($isReadOnly -and $dw -and $dw -match '`[^`]+`') { $problems.Add('read-only task has a Done-when check: a read-only worker cannot create files, so the check must not need any (its findings come back in the result)') }
  if (-not $isReadOnly -and -not $dw) {
    $problems.Add('Done-when: line missing')
  }
  if ($dw) {
    $spans = [regex]::Matches($dw, '`([^`]+)`')
    if ($spans.Count -gt 1) {
      $problems.Add("Done-when has $($spans.Count) backticked spans (expected at most 1)")
    }
    if ($spans.Count -ge 1) {
      $cmd = $spans[0].Groups[1].Value
      if ($cmd -match '&&|\|\|') {
        $problems.Add('Done-when check command contains && or || (breaks Windows PowerShell 5.1)')
      }
    }
  }

  $nonEmpty = @($lines | Where-Object { $_.Trim() -ne '' }).Count
  if ($nonEmpty -gt 25) {
    $problems.Add("body has $nonEmpty non-empty lines (max 25)")
  }

  if (-not $isReadOnly) {
    $rawScope = Get-BodyField $lines 'Scope'
    if ($rawScope) {
      foreach ($entry in ($rawScope -split '[,;]')) {
        $rawItem = $entry.Trim().Trim('`', '"', "'")
        if (-not $rawItem) { continue }
        $norm = ($rawItem.Replace('\', '/') -replace '^\./', '').TrimEnd('/')
        if ([IO.Path]::IsPathRooted($rawItem) -or $rawItem -match '^[a-zA-Z]:|^[/\\]|^~[/\\]' -or $norm -match '(^|/)\.\.(/|$)') {
          $problems.Add("Scope path '$rawItem' is absolute or contains '..'")
        }
        if ($norm.ToLower() -match '(^|/)\.orch(/|$)') {
          $problems.Add("Scope path '$rawItem' is inside .orch/")
        }
      }
    }
  }

  return @($problems)
}

function Get-Scope([string]$brief) {
  $v = Get-BriefField $brief 'Scope'
  if (-not $v) { return @() }
  if ($v -match 'read-only|readonly|none') { return @('(read-only)') }
  $v -split '[,;]' | ForEach-Object { ConvertTo-RelPath $_ } | Where-Object { $_ }
}

# The Done-when command: the first backticked span on the Done-when line.
function Get-CheckCommand([string]$brief) {
  $dw = Get-BriefField $brief 'Done[- ]when'
  if ($dw -match '`([^`]+)`') { $Matches[1] }
}

# Scope and check command are snapshotted into the meta at dispatch, because workers can edit their own brief.
# Older metas without a snapshot fall back to the brief.
function Get-TaskScope([string]$orch, [string]$id, $meta) {
  if (-not $meta) { $meta = Get-Meta $orch $id }
  if ($meta -and $meta.PSObject.Properties['scope']) { return @($meta.scope | Where-Object { $_ }) }
  @(Get-Scope (Join-Path $orch "tasks/$id.md"))
}
function Get-TaskCheckCommand([string]$orch, [string]$id, $meta) {
  if (-not $meta) { $meta = Get-Meta $orch $id }
  if ($meta -and $meta.PSObject.Properties['check_cmd']) { $c = $meta.check_cmd; return $(if ($c -is [string] -and $c) { $c } else { $null }) }   # Windows PowerShell 5.1 may have stored "no command" as {}
  Get-CheckCommand (Join-Path $orch "tasks/$id.md")
}

# ---- dependencies: the brief's "Depends-on: id1, id2" line ----
# A task may not start until every listed task is verified-good: result STATUS is done and the
# independent check says CHECK: pass (or CHECK: none).
function Get-BriefDeps([string]$brief) {
  $v = Get-BriefField $brief 'Depends[- ]on'
  if (-not $v) { return @() }
  @($v -split '[,;\s]+' | ForEach-Object { $_.Trim().Trim('`', '"', "'") } | Where-Object { $_ })
}

# Deps of a task: the queued meta keeps the list it was queued with (the brief may have changed since);
# for everything else the brief is the source.
function Get-TaskDeps([string]$orch, [string]$id, $meta) {
  if (-not $meta) { $meta = Get-Meta $orch $id }
  if ($meta -and $meta.PSObject.Properties['queued'] -and $meta.queued -and $meta.PSObject.Properties['depends_on']) {
    return @($meta.depends_on | Where-Object { $_ } | ForEach-Object { "$_" })
  }
  @(Get-BriefDeps (Join-Path $orch "tasks/$id.md"))
}

# First dependency reachable from $id that has no brief (a dep id without a brief is an error), else $null.
function Find-MissingDep([string]$orch, [string]$id, [string[]]$Seen = @()) {
  foreach ($d in @(Get-BriefDeps (Join-Path $orch "tasks/$id.md"))) {
    if (-not (Test-Path (Join-Path $orch "tasks/$d.md"))) { return $d }
    if ($Seen -contains $d) { continue }
    $m = Find-MissingDep $orch $d (@($Seen) + $d)
    if ($m) { return $m }
  }
  return $null
}

# Dependency cycle reachable from $id as "a -> b -> a", else $null.
function Find-DepCycle([string]$orch, [string]$id, [string[]]$Path = @()) {
  $p = @($Path) + $id
  foreach ($d in @(Get-BriefDeps (Join-Path $orch "tasks/$id.md"))) {
    if ($p -contains $d) { return (($p + $d) -join ' -> ') }
    if (Test-Path (Join-Path $orch "tasks/$d.md")) {
      $c = Find-DepCycle $orch $d $p
      if ($c) { return $c }
    }
  }
  return $null
}

function Test-TaskVerifiedGood([string]$orch, [string]$id) {
  $res = Join-Path $orch "results/$id.md"
  $chk = Join-Path $orch "results/$id.check"
  if (-not (Test-Path $res) -or -not (Test-Path $chk)) { return $false }
  $st = @(Get-Content $res -ErrorAction SilentlyContinue | Where-Object { $_ -match '^STATUS:' } | Select-Object -First 1)
  if (-not $st.Count -or $st[0] -notmatch '^STATUS:\s*done\b') { return $false }
  $first = @(Get-Content $chk -ErrorAction SilentlyContinue | Select-Object -First 1)
  [bool]($first.Count -and $first[0] -match '^CHECK:\s*(pass|none)\b')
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

# Alive = a process with this id exists AND it is the worker, not a new process that got a reused id.
# With $meta: the process start time must match meta.pid_start (recorded at dispatch), or for older metas
# be no later than 60s after meta.started. If the start time can't be read (access denied), assume alive.
function Test-ProcessAlive($procId, $meta = $null) {
  if (-not $procId) { return $false }
  $p = Get-Process -Id $procId -ErrorAction SilentlyContinue
  if (-not $p) { return $false }
  if (-not $meta) { return $true }
  try { $st = $p.StartTime.ToUniversalTime() } catch { return $true }
  try {
    if ($meta.pid_start) { return ([math]::Abs(($st - ([datetime]$meta.pid_start).ToUniversalTime()).TotalSeconds) -lt 2) }
    if ($meta.started) { return ($st -le ([datetime]$meta.started).ToUniversalTime().AddSeconds(60)) }
  } catch { }
  $true
}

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

function Test-ResultComplete([string]$resPath) {
  if (-not (Test-Path $resPath)) { return $false }
  $lines = @(Get-Content $resPath -ErrorAction SilentlyContinue)
  [bool](($lines | Where-Object { $_ -match '^STATUS:' } | Select-Object -First 1) -and
         ($lines | Where-Object { $_ -match '^SUMMARY:' } | Select-Object -First 1))
}

# State of one task: pending | queued | running | stalled | dead | done | blocked | failed | cancelled
function Get-TaskState([string]$orch, [string]$id, $cfg) {
  $res = Join-Path $orch "results/$id.md"
  $meta = Get-Meta $orch $id
  $o = [ordered]@{ Id = $id; State = 'pending'; Agent = ''; Model = ''; Started = $null; IdleMin = 0; Meta = $meta }
  if ($meta) { $o.Agent = $meta.agent; $o.Model = $meta.model; $o.Started = [datetime]$meta.started }
  if (Test-Path (Join-Path $orch "logs/$id.cancelled")) { $o.State = 'cancelled'; return [pscustomobject]$o }
  if (Test-ResultComplete $res) {
    $st = (Get-Content $res -ErrorAction SilentlyContinue | Where-Object { $_ -match '^STATUS:' } | Select-Object -First 1) -replace '^STATUS:\s*', ''
    $o.State = if ($st -match '^(done|blocked|failed|cancelled)') { $Matches[1] } else { 'done' }
    return [pscustomobject]$o
  }
  if (-not $meta) { return [pscustomobject]$o }
  # A queued request has no worker and holds no scope: it is not active. It becomes running only when
  # wait.ps1 re-dispatches it after its dependencies are verified-good.
  if ($meta.PSObject.Properties['queued'] -and $meta.queued) { $o.State = 'queued'; return [pscustomobject]$o }
  $idle = ((Get-Date) - (Get-LastActivity $orch $meta $cfg)).TotalMinutes
  $o.IdleMin = [int]$idle
  if ($meta.pid) {
    $o.State = if (-not (Test-ProcessAlive $meta.pid $meta)) { 'dead' } elseif ($idle -ge $cfg.stall_minutes) { 'stalled' } else { 'running' }
  } else {
    $o.State = if ($idle -ge $cfg.dead_minutes) { 'dead' } elseif ($idle -ge $cfg.stall_minutes) { 'stalled' } else { 'running' }
    if ($meta.conv) {
      # Antigravity: ask the server. IDLE without a result = dead; RUNNING with no new steps for stall_minutes = stalled.
      try {
        $tr = Invoke-AgyRpc (Connect-Agy $cfg -NoStart) 'GetCascadeTrajectory' @{ cascadeId = $meta.conv }
        $sf = Join-Path $orch "logs/$id.agystate.json"
        $prev = if (Test-Path $sf) { Get-Content $sf -Raw | ConvertFrom-Json }
        $steps = [int]$tr.numTotalSteps
        $isIdle = $tr.status -eq 'CASCADE_RUN_STATUS_IDLE'
        $now = (Get-Date).ToString('o')
        $changed = $false
        if (-not $prev -or [int]$prev.steps -ne $steps) { $prev = [pscustomobject]@{ steps = $steps; since = $now; idle_since = $null }; $changed = $true }
        if (-not $prev.PSObject.Properties['idle_since']) { $prev | Add-Member idle_since $null }
        # Antigravity reports IDLE for a moment between steps (e.g. while a long command runs), so a single IDLE
        # reading is not death: it must last agy_idle_dead_minutes with no new steps. (Treating one reading as
        # dead made wait retry live conversations, so two workers edited the same files.)
        if ($isIdle -and -not $prev.idle_since) { $prev.idle_since = $now; $changed = $true }
        elseif (-not $isIdle -and $prev.idle_since) { $prev.idle_since = $null; $changed = $true }
        if ($changed) { $prev | ConvertTo-Json | Set-Content $sf -Encoding utf8 }
        $idle = ((Get-Date) - [datetime]$prev.since).TotalMinutes; $o.IdleMin = [int]$idle
        $age = ((Get-Date) - [datetime]$meta.started).TotalMinutes
        $idleFor = if ($prev.idle_since) { ((Get-Date) - [datetime]$prev.idle_since).TotalMinutes } else { 0 }
        $idleDead = if ($cfg.agy_idle_dead_minutes) { [double]$cfg.agy_idle_dead_minutes } else { 3 }
        if ($isIdle -and $age -ge 1 -and $idleFor -ge $idleDead -and -not (Test-ResultComplete $res)) { $o.State = 'dead' }
        elseif ($isIdle) { $o.State = 'running' }
        else { $o.State = if ($idle -ge $cfg.dead_minutes) { 'dead' } elseif ($idle -ge $cfg.stall_minutes) { 'stalled' } else { 'running' } }
      } catch {}
    }
  }
  [pscustomobject]$o
}

# Runs `opencode models` with its output in a temp file and a time limit. Not a pipe: `opencode models` can start a
# background OpenCode server that inherits the handles and never exits, which would hold the caller's output open.
function Invoke-OcCapture([string]$exe, [string[]]$argv, [int]$TimeoutSec = 45, [switch]$WithStderr) {
  $out = [IO.Path]::GetTempFileName(); $err = [IO.Path]::GetTempFileName()
  try {
    if ($script:OnWindows) {
      # Start-Process with -Redirect* makes the child inherit every inheritable handle, the caller's output pipe
      # included, and the server OpenCode may start keeps it forever. Without -Redirect* Start-Process does not
      # inherit handles, so cmd does the redirecting into the temp files.
      $line = '/d /s /c ""' + $exe + '" ' + ($argv -join ' ') + ' >"' + $out + '" 2>"' + $err + '""'
      $p = Start-Process $env:ComSpec -ArgumentList $line -WindowStyle Hidden -PassThru
    } else {
      $p = Start-Process -FilePath $exe -ArgumentList $argv -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    }
    if (-not $p.WaitForExit($TimeoutSec * 1000)) { try { $p.Kill() } catch { }; return @() }
    $files = if ($WithStderr) { @($out, $err) } else { @($out) }
    @(Get-Content $files -ErrorAction SilentlyContinue | ForEach-Object { ("$_" -replace '\x1b\[[0-9;]*[A-Za-z]', '').Trim() } | Where-Object { $_ })
  } catch { @() }
  finally { Remove-Item $out, $err -Force -ErrorAction SilentlyContinue }
}
function Invoke-OcModelsList([string]$exe, [int]$TimeoutSec = 45) { Invoke-OcCapture $exe @('models') $TimeoutSec }

# Options this OpenCode's `run` accepts (from `opencode run --help`), cached per exe path and file date.
# Empty when the help can't be read: callers then keep every option.
function Get-OcRunFlags([string]$exe) {
  $cache = Join-Path (Split-Path (Get-ProjectsFile) -Parent) 'opencode-run-flags.txt'
  $stamp = try { "$exe|$((Get-Item $exe).LastWriteTimeUtc.Ticks)" } catch { "$exe|?" }
  if (Test-Path $cache) {
    $c = @(Get-Content $cache)
    if ($c.Count -gt 1 -and $c[0] -eq $stamp) { return @($c | Select-Object -Skip 1) }
  }
  $help = @(Invoke-OcCapture $exe @('run', '--help') -WithStderr) -join "`n"
  $flags = @([regex]::Matches($help, '(?<![\w-])--[a-z][a-z0-9-]*') | ForEach-Object { $_.Value } | Sort-Object -Unique)
  if ($flags.Count) {
    try { $d = Split-Path $cache -Parent; if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null }; Set-Content $cache (@($stamp) + $flags) -Encoding utf8 } catch { }
  }
  $flags
}

# Drop the options OpenCode versions differ on (--standalone is new; older npm builds print help and quit on it)
# when this OpenCode doesn't list them. Returns @{ Args; Dropped }.
function Select-OcArgs([string[]]$argv, [string[]]$supported) {
  $r = @{ Args = @(); Dropped = @() }
  if (-not $supported.Count) { $r.Args = @($argv); return $r }
  $optional = @{ '--standalone' = 0; '--auto' = 0; '--format' = 1; '--agent' = 1 }   # flag -> number of values
  for ($i = 0; $i -lt $argv.Count; $i++) {
    $a = $argv[$i]
    if ($optional.ContainsKey($a) -and $supported -notcontains $a) { $r.Dropped += $a; $i += $optional[$a]; continue }
    $r.Args += $a
  }
  $r
}

# Models this user's OpenCode can actually use (`opencode models`), cached for an hour next to the project registry.
# Empty array when the list can't be read (offline, CLI error): callers then skip checking.
function Get-OcModels([string]$exe) {
  $cache = Join-Path (Split-Path (Get-ProjectsFile) -Parent) 'opencode-models.txt'
  if ((Test-Path $cache) -and ((Get-Date) - (Get-Item $cache).LastWriteTime).TotalMinutes -lt 60) {
    $c = @(Get-Content $cache | Where-Object { $_ -match '^\S+/\S+$' })
    if ($c.Count) { return $c }
  }
  $list = @(Invoke-OcModelsList $exe | Where-Object { $_ -match '^\S+/\S+$' })
  if ($list.Count) {
    try { $d = Split-Path $cache -Parent; if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null }; Set-Content $cache $list -Encoding utf8 } catch { }
  }
  $list
}

# Keep only models the user can use; if none is left, pick a free one (oc_free_models order, then any opencode/*-free).
# Returns @{ Models; Dropped; Substitute }.
function Resolve-OcModels([string[]]$wanted, [string[]]$available, $cfg) {
  $r = @{ Models = @(); Dropped = @(); Substitute = $null }
  $wanted = @($wanted | Where-Object { $_ })
  if (-not $available.Count) { $r.Models = $wanted; return $r }   # can't check: leave as is
  foreach ($m in $wanted) { if ($available -contains $m) { $r.Models += $m } else { $r.Dropped += $m } }
  if (-not $r.Models.Count -and $wanted.Count) {
    $pref = @($cfg.oc_free_models | Where-Object { $_ }) + @($available | Where-Object { $_ -match '^opencode/.+-free$' })
    $pick = $pref | Where-Object { $available -contains $_ } | Select-Object -First 1
    if ($pick) { $r.Models = @($pick); $r.Substitute = $pick }
  }
  $r
}

# Projects that ever dispatched a worker, one root per line (sessions.ps1 reads it). Env ORCH_PROJECTS overrides.
function Get-ProjectsFile {
  if ($env:ORCH_PROJECTS) { return $env:ORCH_PROJECTS }
  Join-Path $HOME '.claude/orchestrate/projects.txt'
}
function Register-OrchProject([string]$root) {
  try {
    $f = Get-ProjectsFile
    $root = (Resolve-Path $root).Path.TrimEnd('\', '/')
    $known = if (Test-Path $f) { @(Get-Content $f | Where-Object { $_ }) } else { @() }
    if ($known | Where-Object { $_.TrimEnd('\', '/') -eq $root }) { return }   # -eq is case-insensitive
    $dir = Split-Path $f -Parent
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    Add-Content $f $root -Encoding utf8
  } catch { }   # never break a dispatch over the registry
}

function Get-AllTasks([string]$orch, $cfg) {
  if (-not (Test-Path "$orch/tasks")) { return @() }
  Get-ChildItem "$orch/tasks" -Filter *.md | Sort-Object LastWriteTime | ForEach-Object { Get-TaskState $orch $_.BaseName $cfg }
}

# Tasks that still hold their scope in the shared working tree (worktree tasks never do).
function Get-ActiveTasks([string]$orch, $cfg) {
  Get-AllTasks $orch $cfg | Where-Object { $_.State -in 'running', 'stalled' -and -not $_.Meta.worktree } |
    ForEach-Object { $_ | Add-Member Scope @(Get-TaskScope $orch $_.Id $_.Meta) -PassThru }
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
  $r = @{ Exe = $null; Pre = @(); Port = $hub.httpPort; Token = $hub.csrfToken }
  if (Test-Path $ls) { $r.Exe = $ls; $r.Pre = @('agentapi'); return $r }
  $w = Get-ChildItem (X '~/.gemini/antigravity/bin') -Filter 'agentapi*' -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
  if ($w) { $r.Exe = $w; return $r }
  throw 'Antigravity agentapi not found. Set agy_ls in ~/.claude/orchestrate.config.json.'
}

# Call an Antigravity language-server RPC (Connect protocol, JSON). Internal API: may change with app updates.
function Invoke-AgyRpc($conn, [string]$method, [hashtable]$body) {
  Invoke-RestMethod -Method Post -TimeoutSec 30 -ContentType 'application/json' -Body ($body | ConvertTo-Json -Compress) `
    -Uri "http://127.0.0.1:$($conn.Port)/exa.language_server_pb.LanguageServerService/$method" `
    -Headers @{ 'x-antigravity-csrf-token' = $conn.Token; 'Connect-Protocol-Version' = '1' }
}

# Token usage of an Antigravity task, summed over its model calls. Cached in logs/<id>.tokens.json once fetched.
function Get-AgyTokens([string]$orch, $meta, $cfg) {
  $cache = Join-Path $orch "logs/$($meta.id).tokens.json"
  if (Test-Path $cache) { return Get-Content $cache -Raw | ConvertFrom-Json }
  $t = [ordered]@{ input = 0; output = 0; cache_read = 0; cost = 0.0; found = $false }
  try {
    $c = Connect-Agy $cfg -NoStart
    $r = Invoke-AgyRpc $c 'GetCascadeTrajectoryGeneratorMetadata' @{ cascadeId = $meta.conv }
    foreach ($g in @($r.generatorMetadata)) {
      $u = $g.chatModel.usage; if (-not $u) { continue }
      $t.input += [int64]$u.inputTokens; $t.output += [int64]$u.outputTokens; $t.cache_read += [int64]$u.cacheReadTokens; $t.found = $true
    }
  } catch { return [pscustomobject]$t }
  if ($t.found -and (Test-Path (Join-Path $orch "results/$($meta.id).md"))) { $t | ConvertTo-Json | Set-Content $cache -Encoding utf8 }
  [pscustomobject]$t
}

function Test-GitIgnoredPath([string]$rel, [string[]]$ign) {
  foreach ($ig in $ign) {
    if ($rel -eq $ig -or $rel.StartsWith("$ig/") -or $rel -match "(^|/)$([regex]::Escape($ig))/") { return $true }
  }
  return $false
}

function Set-ChangedFilesGitError {
  $script:ChangedFilesError = if (@($script:GitErr).Count) { ($script:GitErr -join "`n") } else { "git exited $LASTEXITCODE" }
}

# Files changed in a directory since a time (git-aware; respects .gitignore and the ignore list).
function Get-ChangedFiles([string]$dir, [datetime]$since, $cfg, [switch]$AllGitChanges, [string]$BaseSha) {
  $script:ChangedFilesError = $null
  $ign = if ($cfg -and $cfg.ignore) { @($cfg.ignore | Where-Object { $_ }) } else { @() }

  $hasGit = $false; $d = $dir
  while ($d -and -not $hasGit) { $hasGit = Test-Path (Join-Path $d '.git'); $d = Split-Path $d -Parent }
  if (-not $hasGit) {
    # not a git project at all: fall back to modification times (a broken .git still goes to git and reports an error)
    Get-ChildItem $dir -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 20000 | ForEach-Object {
      $rel = $_.FullName.Substring($dir.Length).TrimStart('\', '/').Replace('\', '/')
      if (-not (Test-GitIgnoredPath $rel $ign) -and $_.LastWriteTime -ge $since) { $rel }
    }
    return
  }
  $raw = git -C $dir -c core.quotepath=false status --porcelain -z -uall
  if ($LASTEXITCODE -ne 0) { Set-ChangedFilesGitError; return }

  $statusPaths = New-Object System.Collections.Generic.List[string]
  if ($raw) {
    $entries = ($raw -join "`n") -split "`0"
    for ($i = 0; $i -lt $entries.Count; $i++) {
      $e = $entries[$i]
      if (-not $e -or $e.Length -lt 4) { continue }
      $xy = $e.Substring(0, 2)
      $statusPaths.Add($e.Substring(3))
      if ($xy[0] -eq 'R' -or $xy[1] -eq 'R' -or $xy[0] -eq 'C' -or $xy[1] -eq 'C') { $i++ }
    }
  }

  $diffPaths = New-Object System.Collections.Generic.List[string]
  if ($BaseSha -and $BaseSha.Trim()) {
    $sha = $BaseSha.Trim()
    $null = git -C $dir rev-parse --verify "$sha^{commit}"
    if ($LASTEXITCODE -eq 0) {
      $null = git -C $dir rev-parse --verify HEAD
      if ($LASTEXITCODE -eq 0) {
        $diffRaw = git -C $dir -c core.quotepath=false diff --name-only -z $sha HEAD
        if ($LASTEXITCODE -ne 0) { Set-ChangedFilesGitError; return }
        if ($diffRaw) {
          foreach ($dp in (($diffRaw -join "`n") -split "`0")) {
            if ($dp) { $diffPaths.Add($dp) }
          }
        }
      }
    }
  }

  $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
  foreach ($p in $statusPaths) {
    $rel = $p.Replace('\', '/')
    if (Test-GitIgnoredPath $rel $ign) { continue }
    $full = Join-Path $dir $rel
    if ($AllGitChanges -or -not (Test-Path -LiteralPath $full) -or (Get-Item -LiteralPath $full -Force).LastWriteTime -ge $since) {
      if ($seen.Add($rel)) { $rel }
    }
  }
  foreach ($p in $diffPaths) {
    $rel = $p.Replace('\', '/')
    if (Test-GitIgnoredPath $rel $ign) { continue }
    if ($seen.Add($rel)) { $rel }
  }
}

function Test-GitRepo([string]$dir) {
  $null = git -C $dir rev-parse --is-inside-work-tree 2>$null; $LASTEXITCODE -eq 0
}

# ---------------- OpenCode Go allowance ----------------
# Go models share one allowance. Each request counts its list price against a per-model monthly limit
# (https://opencode.ai/inference/go/v1/models: cost.text.* per 1M tokens, go.monthly_usage.<plan> in $).
# The 5-hour window is 20% of the monthly allowance (https://opencode.ai/docs/console/go/).
# The catalog is cached for a day next to the project registry, so the ranking follows OpenCode's changes.
function Get-GoCatalog([switch]$Refresh) {
  $file = Join-Path (Split-Path (Get-ProjectsFile) -Parent) 'go-models.json'
  $fresh = (Test-Path $file) -and ((Get-Date) - (Get-Item $file).LastWriteTime).TotalHours -lt 24
  if ($Refresh -or -not $fresh) {
    if (-not $env:ORCH_GO_CATALOG_OFFLINE) {
      try {
        $url = if ($env:ORCH_GO_CATALOG_URL) { $env:ORCH_GO_CATALOG_URL } else { 'https://opencode.ai/inference/go/v1/models' }
        $r = Invoke-RestMethod $url -TimeoutSec 20
        if (@($r.data).Count) {
          $dir = Split-Path $file -Parent; if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
          ($r | ConvertTo-Json -Depth 20 -Compress) | Set-Content $file -Encoding utf8
        }
      } catch { }
    }
  }
  if (Test-Path $file) { try { return @((Get-Content $file -Raw | ConvertFrom-Json).data) } catch { } }
  @()
}

# Multiplier in force now (e.g. 2x at peak UTC hours), from the catalog's cost.multipliers.
function Get-GoMultiplier($m, [datetime]$utc = [datetime]::UtcNow) {
  $f = 1.0
  foreach ($x in @($m.cost.multipliers | Where-Object { $_ })) {
    $w = $x.when; $ok = $true
    if ($w.utc_days -and $w.utc_days.in) { $ok = @($w.utc_days.in) -contains $utc.DayOfWeek.ToString().Substring(0, 3).ToLower() }
    if ($ok -and $w.any) {
      $hm = $utc.ToString('HH:mm'); $any = $false
      foreach ($g in @($w.any)) {
        $all = $true
        foreach ($c in @($g.all)) { $h = $c.utc_hours; if ($h.gte -and $hm -lt $h.gte) { $all = $false }; if ($h.lt -and $hm -ge $h.lt) { $all = $false } }
        if ($all) { $any = $true }
      }
      $ok = $any
    }
    if ($ok -and $x.factor) { $f *= [double]$x.factor }
  }
  $f
}

# Dollars of allowance a request costs: tokens x list price (per 1M) x multiplier now.
function Get-GoCost($m, [double]$in, [double]$cacheRead, [double]$out) {
  $c = $m.cost.text
  (($in * [double]$c.input.price) + ($cacheRead * [double]$c.input.cache.read) + ($out * [double]$c.output.price)) / 1e6 * (Get-GoMultiplier $m)
}

# Go chat models with: share of the 5-hour window one typical agent step uses (4k in, 80k cache read,
# 2.5k out incl. reasoning: the median of orchestrate's own runs), and steps per 5-hour window. Cheapest first.
function Get-GoRanking([string]$plan = 'go') {
  @(foreach ($m in @(Get-GoCatalog | Where-Object { $_.type -eq 'chat' })) {
    $lim = [double]$m.go.monthly_usage.$plan
    $step = Get-GoCost $m 4000 80000 2500
    $free = ($step -eq 0)
    $win = if ($lim -gt 0) { 0.2 * $lim } else { 0 }
    [pscustomobject]@{ Id = "opencode-go/$($m.id)"; Name = $m.name; Free = $free; Limit = $lim; StepCost = $step
      StepsPer5h = $(if ($free) { [double]::PositiveInfinity } elseif ($win -gt 0) { [math]::Floor($win / $step) } else { 0 })
      Multiplier = (Get-GoMultiplier $m) }
  }) | Sort-Object @{ e = { -$_.StepsPer5h } }
}

# ---------------- provider usage limits seen by workers ----------------
# limits.json next to the project registry: { "<key>": "<reset time, ISO>" }. Key "opencode-go" covers every Go
# model (one shared allowance); a free model's own limit is keyed by its id.
function Get-LimitsFile { Join-Path (Split-Path (Get-ProjectsFile) -Parent) 'limits.json' }
function Get-ActiveLimits {
  $f = Get-LimitsFile; $r = @{}
  if (Test-Path $f) { try { $o = Get-Content $f -Raw | ConvertFrom-Json; foreach ($p in $o.PSObject.Properties) { $t = [datetime]::Parse($p.Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind); if ($t -gt (Get-Date)) { $r[$p.Name] = $t } } } catch { } }
  $r
}
function Set-OrchLimit([string]$key, [datetime]$until) {
  $f = Get-LimitsFile; $o = [ordered]@{}
  foreach ($k in (Get-ActiveLimits).GetEnumerator()) { $o[$k.Key] = $k.Value.ToString('o') }
  $o[$key] = $until.ToString('o')
  $dir = Split-Path $f -Parent; if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
  ([pscustomobject]$o | ConvertTo-Json) | Set-Content $f -Encoding utf8
}
function Get-LimitKey([string]$model) { if ($model -like 'opencode-go/*' -and $model -notmatch '-free$|contributor') { 'opencode-go' } else { $model } }
# Reset time of the limit covering this model, or $null.
function Get-ModelLimit([string]$model, $limits = $null) {
  if (-not $model) { return $null }
  if ($null -eq $limits) { $limits = Get-ActiveLimits }
  $k = Get-LimitKey $model
  if ($limits.ContainsKey($k)) { $limits[$k] } else { $null }
}

# Classify a worker attempt from its log text (OpenCode JSON events). Returns @{ Kind; Reason; Until }:
#   quota  a usage/rate limit (Go 5-hour/weekly/monthly, free-model limit, HTTP 429); Until = when it resets
#   error  another provider/model error: worth trying the next model
#   stop   the model ended cleanly with text but wrote no result: another model won't fix the brief
#   other  nothing recognisable (crash, other CLI): keep the old behaviour (next model)
function Get-AttemptOutcome([string]$text) {
  $r = @{ Kind = 'other'; Reason = ''; Until = $null }
  if (-not $text) { return $r }
  if ($text -match 'provider\.(go|free)-limit|UsageLimitError|"status":\s*429|"retryAfterMs"|usage limit reached') {
    $r.Kind = 'quota'
    $mm = [regex]::Match($text, '"message":"([^"]{1,240})'); if ($mm.Success) { $r.Reason = $mm.Groups[1].Value }
    $sec = $null
    $ms = [regex]::Match($text, '"retryAfterMs":\s*(\d+)'); if ($ms.Success) { $sec = [double]$ms.Groups[1].Value / 1000 }
    if (-not $sec) { $ra = [regex]::Match($text, 'retry-after\\?":\s*\\?"?(\d+)'); if ($ra.Success) { $sec = [double]$ra.Groups[1].Value } }
    if (-not $sec) { $hm = [regex]::Match($text, 'resets in (\d+)h\s*(\d+)m'); if ($hm.Success) { $sec = [double]$hm.Groups[1].Value * 3600 + [double]$hm.Groups[2].Value * 60 } }
    if (-not $sec) { $sec = 3600 }
    $r.Until = (Get-Date).AddSeconds($sec)
    $r.IsGo = ($text -match 'provider\.go-limit|GoUsageLimitError|OpenCode Go')
    return $r
  }
  if ($text -match '"type":"error"') {
    $r.Kind = 'error'; $mm = [regex]::Match($text, '"message":"([^"]{1,240})'); if ($mm.Success) { $r.Reason = $mm.Groups[1].Value }
    return $r
  }
  $lines = @($text -split "`r?`n" | Where-Object { $_ -match '^\s*\{' })
  if ($lines.Count) {
    $last = $lines | Where-Object { $_ -match '"type":"step_finish"' } | Select-Object -Last 1
    if ($last -and $last -match '"reason":"stop"') {
      $r.Kind = 'stop'
      $tx = $lines | Where-Object { $_ -match '"type":"text"' } | Select-Object -Last 1
      if ($tx) { try { $r.Reason = (($tx | ConvertFrom-Json).part.text -replace '\s+', ' ').Trim() } catch { } }
      if ($r.Reason.Length -gt 400) { $r.Reason = $r.Reason.Substring(0, 400) + '...' }
    }
  }
  $r
}

function Test-GoPaid([string]$model) { $model -like 'opencode-go/*' -and $model -notmatch '-free$|contributor' }
function Test-FreeModel([string]$model) { $model -match '^opencode/.+-free$' -or ($model -like 'opencode-go/*' -and -not (Test-GoPaid $model)) }

# Order and trim the OpenCode model chain [main, fallbacks...] before a worker starts. Returns @{ Models; Warnings }.
#  - models whose allowance is used up (limits.json) are skipped; if that leaves none, a free model is used
#  - a task on a free model never falls back to a paid one
#  - a Go fallback that costs more than 3x the main model per step (catalog prices) is dropped: a fallback
#    runs when the main model fails, and an expensive one can use a whole 5-hour window in minutes
#  - a Go main model gets a free model as the last resort, so hitting the Go limit mid-task doesn't end it
function Select-OcChain([string[]]$models, $cfg, [string[]]$available = @()) {
  $w = New-Object System.Collections.Generic.List[string]
  $models = @($models | Where-Object { $_ } | Select-Object -Unique)
  $limits = Get-ActiveLimits
  $usable = { param($m) (-not $available.Count -or $available -contains $m) -and -not (Get-ModelLimit $m $limits) }
  $freePool = @(@($cfg.oc_free_models) + @($available | Where-Object { $_ -match '^opencode/.+-free$' }) | Where-Object { $_ } | Select-Object -Unique)
  $keep = @($models | Where-Object { & $usable $_ })
  foreach ($m in $models) { $u = Get-ModelLimit $m $limits; if ($u) { $w.Add("OpenCode usage limit for '$m' is used up until $($u.ToString('HH:mm')); not using it.") } }
  if (-not $keep.Count) {
    $pool = if (@($models | Where-Object { Test-GoPaid $_ }).Count -and $cfg.oc_go_last_resort) { @($cfg.oc_go_last_resort) + $freePool } else { $freePool }   # a Go task prefers the configured free last resort
    $pick = $pool | Where-Object { & $usable $_ } | Select-Object -First 1
    if (-not $pick) { return @{ Models = @(); Warnings = @($w) } }
    $w.Add("Using the free model '$pick' instead."); $keep = @($pick)
  }
  $main = $keep[0]
  if (Test-FreeModel $main) {
    $paid = @($keep | Select-Object -Skip 1 | Where-Object { -not (Test-FreeModel $_) })
    if ($paid.Count) { $w.Add("Task is on the free model '$main': not falling back to paid $($paid -join ', ').") }
    $keep = @($keep | Where-Object { Test-FreeModel $_ })
    if ($keep.Count -lt 2) { $nx = $freePool | Where-Object { $_ -ne $main -and (& $usable $_) } | Select-Object -First 1; if ($nx) { $keep += $nx } }
  } elseif (Test-GoPaid $main) {
    $rank = @{}; foreach ($r in @(Get-GoRanking ($(if ($cfg.oc_go_plan) { $cfg.oc_go_plan } else { 'go' })))) { $rank[$r.Id] = $r }
    if ($rank.ContainsKey($main)) {
      $best = $rank.Values | Where-Object { -not $_.Free -and $_.StepsPer5h -gt 0 -and (-not $available.Count -or $available -contains $_.Id) } | Sort-Object { -$_.StepsPer5h } | Select-Object -First 1
      if ($best -and $best.Id -ne $main -and $rank[$main].StepCost -gt 3 * $best.StepCost) {
        $w.Add("'$main' uses about $([math]::Round($rank[$main].StepCost / $best.StepCost))x the Go allowance per step of '$($best.Id)' (a 5-hour window holds ~$($rank[$main].StepsPer5h) of its steps).")
      }
      foreach ($f in @($keep | Select-Object -Skip 1)) {
        if ($rank.ContainsKey($f) -and $rank[$f].StepCost -gt 3 * $rank[$main].StepCost) {
          $w.Add("Not using '$f' as fallback: it uses about $([math]::Round($rank[$f].StepCost / $rank[$main].StepCost))x the Go allowance per step of '$main'.")
          $keep = @($keep | Where-Object { $_ -ne $f })
        }
      }
    }
    if (-not @($keep | Where-Object { Test-FreeModel $_ }).Count) {
      $lr = @(@($cfg.oc_go_last_resort) + $freePool | Where-Object { $_ } | Where-Object { & $usable $_ }) | Select-Object -First 1
      if ($lr) { $keep += $lr }
    }
  }
  @{ Models = @($keep | Select-Object -Unique); Warnings = @($w) }
}

# OpenCode worker usage in the last $Hours across every registered project, per model, from the worker logs
# (each step_finish has a timestamp and tokens; "retrying on <model>" lines mark model switches).
function Get-OcWorkerUsage([double]$Hours = 5) {
  $cut = [DateTimeOffset]::UtcNow.AddHours(-$Hours).ToUnixTimeMilliseconds()
  $since = (Get-Date).AddHours(-$Hours)
  $by = @{}
  $roots = if (Test-Path (Get-ProjectsFile)) { @(Get-Content (Get-ProjectsFile) | Where-Object { $_ -and (Test-Path (Join-Path $_ '.orch/logs')) }) } else { @() }
  foreach ($root in $roots) {
    foreach ($jf in @(Get-ChildItem (Join-Path $root '.orch/logs') -Filter '*.job.json' -ErrorAction SilentlyContinue)) {
      $log = $jf.FullName -replace '\.job\.json$', '.log'
      if (-not (Test-Path $log) -or (Get-Item $log).LastWriteTime -lt $since) { continue }
      try { $job = Get-Content $jf.FullName -Raw | ConvertFrom-Json } catch { continue }
      $cur = @($job.models)[0]; if (-not $cur) { continue }
      foreach ($line in [IO.File]::ReadLines($log)) {
        if ($line -match '^=== no result from previous model; retrying on (\S+) ===') { $cur = $Matches[1]; continue }
        if ($line -notmatch '"step_finish"') { continue }
        $ts = [regex]::Match($line, '"timestamp":(\d+)'); if (-not $ts.Success -or [int64]$ts.Groups[1].Value -lt $cut) { continue }
        try { $p = ($line | ConvertFrom-Json).part } catch { continue }
        if (-not $by.ContainsKey($cur)) { $by[$cur] = [pscustomobject]@{ Model = $cur; Steps = 0; In = 0.0; Cache = 0.0; Out = 0.0; Tasks = @{} } }
        $u = $by[$cur]; $u.Steps++; $u.In += [double]$p.tokens.input; $u.Cache += [double]$p.tokens.cache.read
        $u.Out += [double]$p.tokens.output + [double]$p.tokens.reasoning; $u.Tasks["$(Split-Path $root -Leaf)/$($job.id)"] = 1
      }
    }
  }
  @($by.Values)
}

# Share of a Go 5-hour window used by these usage rows (catalog prices / per-model limits). $null when unknown.
function Get-GoWindowShare($rows, [string]$plan = 'go') {
  $cat = @{}; foreach ($m in @(Get-GoCatalog)) { $cat["opencode-go/$($m.id)"] = $m }
  $share = 0.0; $known = $false
  foreach ($r in @($rows | Where-Object { Test-GoPaid $_.Model })) {
    $m = $cat[$r.Model]; if (-not $m) { continue }
    $lim = [double]$m.go.monthly_usage.$plan; if ($lim -le 0) { continue }
    $share += (Get-GoCost $m $r.In $r.Cache $r.Out) / (0.2 * $lim); $known = $true
  }
  if ($known) { $share } else { $null }
}
