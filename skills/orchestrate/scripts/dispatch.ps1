<#
Dispatch a task brief to a worker agent (non-blocking).
  -Agent    agy | oc | any key under "agents" in config.json (codex, gemini, aider, claude, ...)
  -Id       task id; the brief must exist at <Root>/.orch/tasks/<Id>.md
  -Model    "" (agent default) | cheap | <model id>
  -Worktree run in an isolated git worktree on branch orch/<Id> (merge later with integrate.ps1)
  -ReadOnly worker must not edit files (enforced for oc/codex/claude, contract-only for others)
  -Force    skip the running-task and scope-overlap guards
  -Strict   fail dispatch if brief linting finds any problem
A brief "Depends-on: id1, id2" line queues the task (QUEUED <id> waiting for: <deps>) until every dep is
verified-good; wait.ps1 then releases it. No worker starts and no scope is held while queued.
Prints: DISPATCHED <agent> <id> <model> <handle> | QUEUED <id> waiting for: <deps>
#>
param(
  [Parameter(Mandatory)][string]$Agent,
  [Parameter(Mandatory)][string]$Id,
  [string]$Model = '',
  [string]$Root = (Get-Location).Path,
  [switch]$Worktree,
  [switch]$ReadOnly,
  [switch]$Force,
  [switch]$Retry,
  [switch]$Strict
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$Root = (Resolve-Path $Root).Path
$orch = Join-Path $Root '.orch'
Initialize-Orch $orch

$brief = Join-Path $orch "tasks/$Id.md"
if (-not (Test-Path $brief)) { throw "Brief not found: $brief" }
$result = Join-Path $orch "results/$Id.md"
$old = Get-Meta $orch $Id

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

# ---- dependencies: "Depends-on: id1, id2" ----
# A task may not start until every listed task is verified-good (result STATUS: done plus CHECK: pass/none).
# When they are not, dispatch records a queued request instead of starting a worker; wait.ps1 releases it.
# A queued task holds no scope, so scope guards are only checked when it is released.
$deps = @(Get-BriefDeps $brief)
if ($deps.Count) {
  $missingDep = Find-MissingDep $orch $Id
  if ($missingDep) { throw "Depends-on: task '$missingDep' has no brief (.orch/tasks/$missingDep.md)" }
  $cycle = Find-DepCycle $orch $Id
  if ($cycle) { throw "Depends-on cycle refused: $cycle" }
}
$depsGood = $true
foreach ($d in $deps) { if (-not (Test-TaskVerifiedGood $orch $d)) { $depsGood = $false; break } }
$queueing = ($deps.Count -gt 0 -and -not $depsGood)

# ---- guards: never interfere with work that is still running (this session or an earlier one) ----
$scope = if ($ReadOnly) { @('(read-only)') } else { @(Get-Scope $brief) }
if (-not $Force) {
  $active = @(Get-ActiveTasks $orch $cfg)
  if ($active | Where-Object Id -eq $Id) { throw "Task '$Id' is still running. Wait, cancel it (cancel.ps1), or pick a new id." }
  if (-not $scope.Count) { throw "Brief has no 'Scope:' line. Add one (files/folders the worker may edit), or use -ReadOnly." }
  if (-not $queueing -and -not $Worktree) {
    foreach ($t in $active) {
      $hit = Test-ScopeOverlap $scope $t.Scope
      if ($hit) { throw "Scope conflict with running task '$($t.Id)' ($($t.Agent), idle $($t.IdleMin)m): $hit. Wait, use -Worktree, or -Force." }
    }
  }
}

# ---- lint the brief body (above the Worker contract) before touching any state ----
$rawBrief = Get-Content $brief -Raw
$body = ($rawBrief -split "`r?`n---`r?`n## Worker contract", 2 | Select-Object -First 1)
if ($null -eq $body) { $body = '' }
$isReadOnly = [bool]($ReadOnly -or ($scope -contains '(read-only)'))
$lintProblems = @(Get-BriefLintProblems $body $isReadOnly)
foreach ($p in $lintProblems) {
  Write-Warning "brief ${Id}: $p"
}
if ($Strict -and $lintProblems.Count -gt 0) {
  throw "Brief '$Id' failed lint (-Strict): $($lintProblems -join '; ')"
}
# Derived per-task files are always rebuilt by the new run; stale copies (an old verify script
# could still hold the previous Done-when command) must never leak into a (re)dispatch.
# A retry must never run next to the previous attempt: if the old worker is in fact still alive (a false "dead"),
# both would edit the same files. Stop it first.
if ($Retry -and $old) {
  if ($old.conv) {
    try { $null = Invoke-AgyRpc (Connect-Agy $cfg -NoStart) 'ForceStopCascadeTree' @{ conversationId = $old.conv } } catch { }
  }
  if ($old.pid -and (Test-ProcessAlive $old.pid $old)) {
    # taskkill reports children that already exited on stderr; under 'Stop' Windows PowerShell 5.1 would turn that
    # into a terminating error and abort the retry
    $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { if ($script:OnWindows) { taskkill /PID $old.pid /T /F 2>&1 | Out-Null } else { Stop-Process -Id $old.pid -Force -ErrorAction SilentlyContinue } }
    catch { } finally { $ErrorActionPreference = $eap }
  }
}
$stale = @($result, "$orch/results/$Id.check", "$orch/logs/$Id.cancelled",
  "$orch/logs/$Id.agystate.json", "$orch/logs/$Id.tokens.json",
  "$orch/logs/$Id.verify.ps1", "$orch/logs/$Id.verify.out", "$orch/logs/$Id.verify.out.err")
foreach ($f in $stale) { if (Test-Path $f) { Remove-Item $f -Force } }

# ---- dependencies not verified-good yet: record a queued request, start nothing ----
# The meta carries everything a release needs (agent/model/flags). No pid/conv, no port block and no
# worktree are created now: the task holds no scope until wait.ps1 re-dispatches it.
if ($queueing) {
  $qworkdir = $Root; $qbranch = $null
  if ($Worktree) {
    if (Test-GitRepo $Root) {
      $repo = Split-Path $Root -Leaf
      $wtBase = X ($cfg.worktree_dir.Replace('{repo}', $repo))
      if (-not [IO.Path]::IsPathRooted($wtBase)) { $wtBase = Join-Path $Root $wtBase }
      $qworkdir = [IO.Path]::GetFullPath((Join-Path $wtBase $Id))
    }
    $qbranch = "orch/$Id"
  }
  $qcheck = Get-CheckCommand $brief
  $qmeta = [ordered]@{ id = $Id; agent = $Agent; model = $(if ($Model) { $Model } else { '(agent default)' })
    started = (Get-Date).ToString('o'); pid = $null; conv = $null
    workdir = $qworkdir; worktree = [bool]$Worktree; branch = $qbranch; readonly = [bool]$ReadOnly; port_base = $null
    scope = @($scope | ForEach-Object { [string]$_ }); check_cmd = $(if ($qcheck) { [string]$qcheck } else { $null })
    base_sha = $null; baseline = $null; retries = 0; queued = $true; depends_on = @($deps) }
  Save-Meta $orch ([pscustomobject]$qmeta)
  if (-not $env:ORCH_NO_BOARD) { try { & "$PSScriptRoot/board.ps1" -Root $Root | Out-Null } catch { } }
  Write-Event $orch @{ ev = 'queued'; id = $Id; agent = $Agent; deps = @($deps) }
  "QUEUED $Id waiting for: $($deps -join ', ')"
  return
}

# ---- work directory (shared tree or isolated worktree) ----
$workdir = $Root; $branch = $null
if ($Worktree) {
  if (-not (Test-GitRepo $Root)) { throw '-Worktree needs a git repository with at least one commit.' }
  $repo = Split-Path $Root -Leaf
  $wtBase = X ($cfg.worktree_dir.Replace('{repo}', $repo))
  if (-not [IO.Path]::IsPathRooted($wtBase)) { $wtBase = Join-Path $Root $wtBase }
  $workdir = [IO.Path]::GetFullPath((Join-Path $wtBase $Id))
  $branch = "orch/$Id"
  if (-not (Test-Path $workdir)) {
    $dirty = git -C $Root status --porcelain 2>$null | Where-Object { $_ -notmatch '\.orch/' }
    if ($dirty) { Write-Warning "Uncommitted changes in $Root are NOT in the worktree. Commit first if the worker needs them." }
    git -C $Root worktree add -q -b $branch $workdir HEAD 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { git -C $Root worktree add -q $workdir $branch 2>&1 | Out-Null }
    if ($LASTEXITCODE -ne 0) { throw "git worktree add failed for $workdir" }
  }
}

# ---- (re)write the worker contract onto the brief ----
$rule = if ($ReadOnly) { 'This is a READ-ONLY task: you may read anything and run commands (tests, builds, linters), but do not create, edit or delete any file except your result file; put any scratch output in the scratch folder below. If you are not allowed to write files at all, print the result block below as your final message instead.' }
        else { 'Edit ONLY the files listed under Scope above. If you must touch anything else, stop and report `STATUS: blocked`.' }
$limit = if ($ReadOnly) { 'max 300 words; list findings under NOTES as `file:line | severity | issue | fix`' } else { 'max 150 words total' }
# runtime isolation: a unique 10-port block and scratch folder per task (stable across retries).
# The registry is the set of *.meta.json files, so picking a block and publishing the stub must
# happen under one exclusive lock: parallel dispatches otherwise read the same set (workers have
# not written their metas yet) and all pick the same port.
$logsDir = Join-Path $orch 'logs'
$lockPath = Join-Path $logsDir 'ports.lock'
$deadline = (Get-Date).AddSeconds(10)
$portsLock = $null
while (-not $portsLock) {
  try {
    $portsLock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
  } catch {
    if ((Get-Date) -ge $deadline) {
      throw "Timed out after 10 s waiting for the port reservation lock '$lockPath'. Another dispatch is still holding it; retry when it finishes."
    }
    Start-Sleep -Milliseconds 100
  }
}
try {
  # The registry of reserved blocks lives in the lock file itself ({ "<id>": <port_base> }) and is only read and
  # written while the lock is held, so it is always consistent. (Meta files are not a safe registry: they are
  # swapped in atomically, and a directory listing taken at that instant misses them.)
  $reg = @{}
  $raw = (New-Object IO.StreamReader($portsLock, [Text.Encoding]::UTF8, $true, 4096, $true)).ReadToEnd()
  if ($raw.Trim()) { try { ($raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $reg[$_.Name] = [int]$_.Value } } catch { } }
  if ($reg.ContainsKey($Id)) { $portBase = $reg[$Id] }   # stable across retries and re-dispatches
  else {
    # older tasks (dispatched before the registry existed) are still honoured through their metas
    $used = New-Object System.Collections.Generic.List[int]
    foreach ($v in $reg.Values) { $used.Add($v) }
    foreach ($mf in Get-ChildItem $logsDir -Filter '*.meta.json' -ErrorAction SilentlyContinue) {
      try { $j = Get-Content $mf.FullName -Raw -ErrorAction Stop | ConvertFrom-Json; if ($j -and $j.port_base) { $used.Add([int]$j.port_base) } } catch { }
    }
    if ($old -and $old.port_base) { $portBase = [int]$old.port_base }
    else {
      $pb = [int]$cfg.port_base_start; if (-not $pb) { $pb = 20000 }
      while ($used -contains $pb) { $pb += 10 }
      $portBase = $pb
    }
    $reg[$Id] = $portBase
    $bytes = [Text.Encoding]::UTF8.GetBytes(($reg | ConvertTo-Json -Compress))
    $portsLock.SetLength(0); $portsLock.Position = 0; $portsLock.Write($bytes, 0, $bytes.Length); $portsLock.Flush()
  }
  # Stub meta (id, port_base, started) so status/guards see the task while the worker is still starting;
  # the full meta replaces it after the worker is launched.
  $stubFile = Join-Path $logsDir "$Id.meta.json"
  $stubTmp = "$stubFile.tmp"
  ([ordered]@{ id = $Id; port_base = $portBase; started = (Get-Date).ToString('o') } | ConvertTo-Json) |
    Set-Content $stubTmp -Encoding utf8
  if (Test-Path $stubFile) { [IO.File]::Replace($stubTmp, $stubFile, [NullString]::Value) } else { [IO.File]::Move($stubTmp, $stubFile) }
} finally {
  if ($portsLock) { $portsLock.Dispose() }
}
# If anything below fails, don't leave the stub behind (it would look like a running task and hold the id):
# put back the previous record, or remove it.
$script:StubPending = $true
trap {
  if ($script:StubPending) {
    if ($old) { Save-Meta $orch $old } else { Remove-Item (Join-Path $logsDir "$Id.meta.json") -Force -ErrorAction SilentlyContinue }
  }
  break
}
$tmp = Join-Path $orch "tmp/$Id"; New-Item -ItemType Directory -Force $tmp | Out-Null
$env:ORCH_PORT_BASE = "$portBase"; $env:ORCH_TMP = $tmp; $env:ORCH_TASK_ID = $Id   # inherited by CLI workers
$c = (Get-Content "$script:SkillDir/contract.md" -Raw).Replace('{AGENT}', $Agent).Replace('{ID}', $Id).
     Replace('{WORKDIR}', $workdir.Replace('\', '/')).Replace('{ORCH}', $orch.Replace('\', '/')).Replace('{SCOPE_RULE}', $rule).Replace('{LIMIT}', $limit).
     Replace('{PORTS}', "$portBase-$($portBase + 9)").Replace('{TMP}', $tmp.Replace('\', '/'))
Set-Content $brief ($body.TrimEnd() + "`n" + $c) -Encoding utf8
$prompt = "Read the task brief at $($brief.Replace('\', '/')) and carry it out completely, following its Worker contract section."

# Snapshot scope and check command now: the worker can edit its brief, so verify.ps1 must not trust it later.
# A retry keeps the original snapshot (the dead worker may have edited the brief).
if ($Retry -and $old -and $old.PSObject.Properties['check_cmd']) { $checkCmd = Get-TaskCheckCommand $orch $Id $old; $scope = @($old.scope) }
else { $checkCmd = Get-CheckCommand $brief }
if ($checkCmd) {
  $first = ($checkCmd.Trim() -split '[\s(]+')[0]
  $isCode = $first -match '^(if|foreach|for|while|do|switch|try|exit|return|throw)$' -or $first -match '^[\$\(&\.\[@"'']' -or -not $first
  if (-not $isCode -and -not (Get-Command $first -ErrorAction SilentlyContinue) -and -not (Test-Path (Join-Path $workdir $first))) {
    Write-Warning "Done-when: '$first' is not a known command. Only the check command goes in backticks; write formats and examples without them."
  }
}

function Get-GitBlobHashes([string]$dir, [string[]]$paths) {
  $map = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)
  $idx = 0
  while ($idx -lt $paths.Length) {
    $batch = New-Object System.Collections.Generic.List[string]
    $chars = 0
    while ($idx -lt $paths.Length -and $batch.Count -lt 100 -and ($batch.Count -eq 0 -or ($chars + $paths[$idx].Length + 3) -le 16000)) {
      $batch.Add($paths[$idx])
      $chars += $paths[$idx].Length + 3
      $idx++
    }
    $arr = $batch.ToArray()
    $out = @(git -C $dir hash-object -- @arr | Where-Object { $_ -and "$_".Trim() })
    if ($LASTEXITCODE -eq 0 -and $out.Count -eq $arr.Length) {
      for ($j = 0; $j -lt $arr.Length; $j++) { $map[$arr[$j]] = $out[$j].Trim() }
    } else {
      foreach ($p in $arr) {
        $one = @(git -C $dir hash-object -- $p | Where-Object { $_ -and "$_".Trim() })
        if ($LASTEXITCODE -eq 0 -and $one.Count -eq 1) { $map[$p] = $one[0].Trim() }
      }
    }
  }
  return $map
}

function Get-RepoBaseline([string]$dir, $cfg) {
  if (-not (Test-GitRepo $dir)) { return $null }
  $raw = git -C $dir -c core.quotepath=false status --porcelain -z -uall
  if ($LASTEXITCODE -ne 0) { return $null }

  $ign = if ($cfg -and $cfg.ignore) { @($cfg.ignore | Where-Object { $_ }) } else { @() }
  $baseline = [ordered]@{}
  $toHash = New-Object System.Collections.Generic.List[string]
  $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)

  if ($raw) {
    $entries = ($raw -join "`n") -split "`0"
    for ($i = 0; $i -lt $entries.Count; $i++) {
      $e = $entries[$i]
      if (-not $e -or $e.Length -lt 4) { continue }
      $xy = $e.Substring(0, 2)
      $rel = $e.Substring(3).Replace('\', '/')
      if ($xy[0] -eq 'R' -or $xy[1] -eq 'R' -or $xy[0] -eq 'C' -or $xy[1] -eq 'C') { $i++ }
      if (Test-GitIgnoredPath $rel $ign) { continue }
      if (-not $seen.Add($rel)) { continue }

      $full = Join-Path $dir $rel
      if (-not (Test-Path -LiteralPath $full)) {
        $baseline[$rel] = 'deleted'
      } elseif (Test-Path -LiteralPath $full -PathType Leaf) {
        $baseline[$rel] = $null
        $toHash.Add($rel)
      } else {
        $null = $seen.Remove($rel)
        continue
      }
      if ($baseline.Count -ge 2000) { break }
    }
  }

  if ($toHash.Count -gt 0) {
    $hashes = Get-GitBlobHashes $dir $toHash.ToArray()
    foreach ($p in $toHash) {
      if ($hashes.ContainsKey($p)) { $baseline[$p] = $hashes[$p] }
      else { $baseline.Remove($p) }
    }
  }
  return $baseline
}

$baseline = if (-not $Worktree) { Get-RepoBaseline $workdir $cfg } else { $null }
$meta = [ordered]@{ id = $Id; agent = $Agent; model = ''; started = (Get-Date).ToString('o'); pid = $null; conv = $null
  workdir = $workdir; worktree = [bool]$Worktree; branch = $branch; readonly = [bool]$ReadOnly; port_base = $portBase
  scope = @($scope | ForEach-Object { [string]$_ }); check_cmd = $(if ($checkCmd) { [string]$checkCmd } else { $null })
  base_sha = if (Test-GitRepo $workdir) { (git -C $workdir rev-parse HEAD 2>$null) } else { $null }
  baseline = $baseline
  retries = if ($Retry -and $old) { [int]$old.retries + 1 } else { 0 }
  depends_on = @($deps) }

if ($Agent -eq 'agy') {
  # ---------------- Antigravity (local agentapi) ----------------
  if (-not $Model) { $Model = $cfg.agy_model } elseif ($Model -eq 'cheap') { $Model = $cfg.agy_model_cheap }
  $c = Connect-Agy $cfg; $ls = $c.Exe; $pre = $c.Pre
  $out = & $ls @pre new-conversation "--model=$Model" "--title=orch-$Id" $prompt 2>&1 | Out-String
  if ($out -match 'no available model') {
    $tier = if ($Model -eq $cfg.agy_model_cheap -or $Model -match 'flash') { 'flash' } else { 'pro' }
    $Model = $tier
    $out = & $ls @pre new-conversation "--model=$tier" "--title=orch-$Id" $prompt 2>&1 | Out-String
  }
  $m = [regex]::Match($out, '"conversationId":\s*"([^"]+)"')
  if (-not $m.Success) { throw "Antigravity dispatch failed: $out" }
  $meta.conv = $m.Groups[1].Value; $meta.model = $Model
  $handle = "conv=$($meta.conv)"
}
else {
  # ---------------- CLI agents (OpenCode or any configured CLI) ----------------
  if ($Agent -eq 'oc') {
    # --standalone: private server that dies with the worker, so cancel really stops it. Not every OpenCode
    # build has it (1.19.6 rejects it), so it is dropped below when 'opencode run --help' does not list it.
    $def = [pscustomobject]@{ exe = $cfg.oc_exe; args = @('run', '--standalone', '--auto', '--format', 'json')
      readonly_args = @('run', '--standalone', '--auto', '--format', 'json', '--agent', 'plan'); model_flag = '-m'; prompt_flag = $null
      model = $cfg.oc_model; model_cheap = $cfg.oc_model_cheap; fallback = $cfg.oc_fallback }
    $alt = 'opencode-cli', 'opencode'
  } else {
    $def = $cfg.agents.$Agent
    if (-not $def) { throw "Unknown agent '$Agent'. Use agy, oc, or one of: $(($cfg.agents.PSObject.Properties.Name) -join ', ')" }
    $alt = @($def.exe)
  }
  $exe = X $def.exe
  if (-not ($exe -and (Test-Path $exe))) {
    $exe = Find-Exe $alt
    if (-not $exe) { throw "'$Agent' CLI not found (tried $($alt -join ', ')). Install it or set its exe in ~/.claude/orchestrate.config.json." }
  }
  if ($Agent -eq 'oc') {
    # Keep --standalone only if this OpenCode build lists it; otherwise the worker exits at once with the help text.
    $runHelp = (& $exe run --help 2>&1 | Out-String)
    if ($runHelp -notmatch '--standalone') {
      Write-Warning "OpenCode at '$exe' does not support --standalone; starting it without that flag (cancel.ps1 may not stop its private server)."
      $def.args = @($def.args | Where-Object { $_ -ne '--standalone' })
      $def.readonly_args = @($def.readonly_args | Where-Object { $_ -ne '--standalone' })
    }
  }
  if (-not $Model) { $Model = $def.model } elseif ($Model -eq 'cheap') { $Model = if ($def.model_cheap) { $def.model_cheap } else { $def.model } }
  $models = @($Model)
  if ($def.fallback -and $def.fallback -ne $Model) { $models += $def.fallback }
  if ($Agent -eq 'oc' -and @($models | Where-Object { $_ }).Count) {
    # Only run models this user's OpenCode can use: an opencode-go/* model needs the paid Go plan, and a free model
    # id can be retired. Unknown ids are dropped; if none is left, an available free model is used instead.
    $chk = Resolve-OcModels $models (Get-OcModels $exe) $cfg
    foreach ($d in $chk.Dropped) { Write-Warning "OpenCode model '$d' is not available to this account ('opencode models'); skipping it." }
    if ($chk.Substitute) { Write-Warning "Using the free model '$($chk.Substitute)' instead. Set oc_model in ~/.claude/orchestrate.config.json to choose." }
    elseif (-not $chk.Models.Count) { throw "None of the OpenCode models ($($models -join ', ')) is available and no free model was found. Run 'opencode models' and set oc_model in ~/.claude/orchestrate.config.json." }
    $models = @($chk.Models); $Model = $models[0]
  }
  $args0 = if ($ReadOnly -and $def.readonly_args) { $def.readonly_args } else { $def.args }
  if ($ReadOnly -and -not $def.readonly_args) { Write-Warning "$Agent has no enforced read-only mode; relying on the contract." }
  # A worktree lives outside the repo, so .orch (brief, results, board) is outside the worker's work directory:
  # grant access explicitly for agents that sandbox file access to their cwd (e.g. Claude CLI --add-dir).
  if ($workdir -ne $Root -and $def.add_dir_flag) { $args0 = @($args0) + @($def.add_dir_flag, $orch.Replace('\', '/')) }
  $log = Join-Path $orch "logs/$Id.log"
  if (Test-Path $log) { Remove-Item $log -Force }
  $job = [ordered]@{ exe = $exe; args = @($args0); model_flag = $def.model_flag; models = $models
    prompt_flag = $def.prompt_flag; prompt = $prompt; result = $result; log = $log; orch = $orch; id = $Id }
  $jobFile = Join-Path $orch "logs/$Id.job.json"
  $job | ConvertTo-Json -Depth 4 | Set-Content $jobFile -Encoding utf8
  $sp = @{ FilePath = $script:PsExe; WorkingDirectory = $workdir; PassThru = $true
    ArgumentList = "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot/run-worker.ps1`" -Job `"$jobFile`"" }
  if ($script:OnWindows) { $sp.WindowStyle = 'Hidden' }
  $p = Start-Process @sp
  $meta.pid = $p.Id; try { $meta.pid_start = $p.StartTime.ToUniversalTime().ToString('o') } catch { }; $meta.model = if ($Model) { $Model } else { '(agent default)' }
  $handle = "pid=$($p.Id)" + $(if ($models.Count -gt 1) { " fallback=$($models[1])" } else { '' })
}

Save-Meta $orch ([pscustomobject]$meta); $script:StubPending = $false
Register-OrchProject $Root   # for the cross-project sessions view (sessions.ps1)
if (-not $env:ORCH_NO_BOARD) { try { & "$PSScriptRoot/board.ps1" -Root $Root | Out-Null } catch { } }   # keep .orch/board.md current
Write-Event $orch @{ ev = 'dispatch'; id = $Id; agent = $Agent; model = $meta.model; worktree = [bool]$Worktree; readonly = [bool]$ReadOnly; retry = $meta.retries }
"DISPATCHED $Agent $Id $($meta.model) $handle" + $(if ($Worktree) { " worktree=$workdir" } else { '' }) +
  $(if ($checkCmd) { " check=``$checkCmd``" } else { ' check=none' })
