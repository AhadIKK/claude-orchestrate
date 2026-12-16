<#
Dispatch many briefs at once, each to its own worker and model: a swarm where every worker does the task it
was given. Everything is checked first; if anything is wrong, nothing starts.
  swarm.ps1 -Id a,b,c          these briefs        swarm.ps1        every brief in .orch/tasks not dispatched yet
  -Plan                        print the plan (id, agent, model, scope, depends, why) and stop
  -Worktree                    every task in its own git worktree       -Strict   brief lint problems block
  -PerModel <n>                spread: at most n OpenCode tasks per free model at once (default: config
                               swarm_per_model, 2); free models hit rate limits (HTTP 429) when one gets them all
Who does each task: the brief's Agent: line, else route.ps1's pick from past results, else by Kind:
(ui, research, docs -> agy; anything else -> oc). Which model: the brief's Model: line (cheap | <id>), else
the agent's default; OpenCode tasks on free models are spread over oc_free_models (fastest first).
Checks before anything starts: brief exists, Goal and Scope lines, known agent, OpenCode model this account
can use, no two tasks (or a running task) with overlapping scopes unless one depends on the other,
no missing or circular Depends-on.
Prints the plan, then one DISPATCHED/QUEUED line per task.
#>
param([string[]]$Id = @(), [string]$Root = (Get-Location).Path, [switch]$Plan, [switch]$Worktree, [switch]$Strict,
  [int]$PerModel = 0)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$Root = (Resolve-Path $Root).Path
$orch = Join-Path $Root '.orch'
Initialize-Orch $orch
if (-not $PerModel) { $PerModel = if ($cfg.PSObject.Properties['swarm_per_model'] -and $cfg.swarm_per_model) { [int]$cfg.swarm_per_model } else { 2 } }

$Id = @($Id | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if (-not $Id.Count) {
  $Id = @(Get-ChildItem (Join-Path $orch 'tasks') -Filter '*.md' -ErrorAction SilentlyContinue |
      ForEach-Object { $_.BaseName } | Where-Object { -not (Get-Meta $orch $_) } | Sort-Object)
  if (-not $Id.Count) { throw "No briefs to dispatch: every brief in .orch/tasks has been dispatched. Write new ones or pass -Id." }
}
$dupe = $Id | Group-Object | Where-Object Count -gt 1 | Select-Object -First 1
if ($dupe) { throw "Task '$($dupe.Name)' is listed twice." }

$problems = New-Object System.Collections.Generic.List[string]
$known = Get-KnownAgents $cfg
$kindAgent = @{ ui = 'agy'; research = 'agy'; docs = 'agy' }
$tasks = @()
foreach ($i in $Id) {
  $brief = Join-Path $orch "tasks/$i.md"
  if (-not (Test-Path $brief)) { $problems.Add("${i}: no brief at .orch/tasks/$i.md"); continue }
  $raw = Get-Content $brief -Raw
  $body = ($raw -split "`r?`n---`r?`n## Worker contract", 2)[0]
  $scope = @(Get-Scope $brief); $ro = $scope -contains '(read-only)'
  $lint = @(Get-BriefLintProblems $body $ro)
  foreach ($p in $lint) { if ($Strict -or $p -match 'no Goal') { $problems.Add("${i}: $p") } else { Write-Warning "brief ${i}: $p" } }
  if (-not $scope.Count) { $problems.Add("${i}: no Scope: line (files/folders it may edit, or read-only)") }
  $meta = Get-Meta $orch $i
  if ($meta -and -not ($meta.PSObject.Properties['queued'] -and $meta.queued)) {
    if (Test-ProcessAlive $meta.pid $meta) { $problems.Add("${i}: already running") }
  }

  $agent = Get-BriefBodyField $brief 'Agent'; $why = 'brief'
  if (-not $agent) {
    $r = @(& "$PSScriptRoot/route.ps1" -Brief $i -Root $Root 2>$null) | Where-Object { "$_" -match '^ROUTE: (\S+)' } | Select-Object -Last 1
    if ($r -and "$r" -notmatch '^ROUTE: no history' -and "$r" -match '^ROUTE: (\S+)(?: -Model (\S+))?') {
      $agent = $Matches[1]; $why = 'route (past results)'; $routeModel = $Matches[2]
    } else {
      $kind = Get-BriefBodyField $brief 'Kind'
      $agent = if ($kind -and $kindAgent.ContainsKey($kind.ToLower())) { $kindAgent[$kind.ToLower()] } else { 'oc' }
      $why = if ($kind) { "kind $kind" } else { 'default' }; $routeModel = $null
    }
  } else { $routeModel = $null }
  if ($known -notcontains $agent) { $problems.Add("${i}: unknown agent '$agent' (use $($known -join ', '))") }
  $model = Get-BriefModel $brief; $modelWhy = if ($model) { 'brief' } else { '' }
  if (-not $model -and $routeModel) { $model = $routeModel; $modelWhy = 'route' }
  $tasks += [pscustomobject]@{ Id = $i; Agent = $agent; Model = $model; ModelWhy = $modelWhy; Scope = $scope; ReadOnly = $ro
    Deps = @(Get-BriefDeps $brief); Why = $why }
}

# Depends-on: every dep needs a brief, no cycles
foreach ($t in $tasks) {
  if (-not $t.Deps.Count) { continue }
  $miss = Find-MissingDep $orch $t.Id; if ($miss) { $problems.Add("$($t.Id): Depends-on '$miss' has no brief") }
  $cyc = Find-DepCycle $orch $t.Id; if ($cyc) { $problems.Add("$($t.Id): Depends-on cycle $cyc") }
}
function Get-AllDeps([string]$id, [string[]]$seen = @()) {
  foreach ($d in @(Get-BriefDeps (Join-Path $orch "tasks/$id.md"))) {
    if ($seen -contains $d) { continue }
    $seen += $d; $d; Get-AllDeps $d $seen
  }
}

# Scopes: no two tasks of the batch may overlap unless one waits for the other (or both run in worktrees);
# none may overlap a task that is already running.
if (-not $Worktree) {
  for ($a = 0; $a -lt $tasks.Count; $a++) {
    for ($b = $a + 1; $b -lt $tasks.Count; $b++) {
      $x = $tasks[$a]; $y = $tasks[$b]
      $hit = Test-ScopeOverlap $x.Scope $y.Scope
      if (-not $hit) { continue }
      if (@(Get-AllDeps $x.Id) -contains $y.Id -or @(Get-AllDeps $y.Id) -contains $x.Id) { continue }
      $problems.Add("$($x.Id) and $($y.Id) both edit $hit. Split the scopes, add Depends-on, or use -Worktree.")
    }
  }
  $active = @(Get-ActiveTasks $orch $cfg | Where-Object { $Id -notcontains $_.Id })
  foreach ($t in $tasks) { foreach ($r in $active) {
      $hit = Test-ScopeOverlap $t.Scope $r.Scope
      if ($hit -and -not $t.Deps.Count) { $problems.Add("$($t.Id) overlaps running task '$($r.Id)': $hit") }
  } }
}

# OpenCode models: designated ids must be usable by this account; tasks without one are spread over the free list
$ocTasks = @($tasks | Where-Object Agent -eq 'oc')
if ($ocTasks.Count) {
  $exe = X $cfg.oc_exe
  if (-not ($exe -and (Test-Path $exe))) { $exe = Find-Exe @('opencode-cli', 'opencode') }
  $avail = if ($exe) { @(Get-OcModels $exe) } else { @() }
  foreach ($t in $ocTasks) {
    if ($t.Model -and $t.Model -ne 'cheap' -and $avail.Count -and $avail -notcontains $t.Model) {
      $hint = if ($t.Model -like 'opencode-go/*') { ' (Go models need the paid Go plan)' } else { '' }
      $problems.Add("$($t.Id): model '$($t.Model)' is not available to this account$hint. See /orchestrate:models.")
    }
  }
  $base = [string]$cfg.oc_model
  if ($base -match '^opencode/.+-free$') {
    $pool = @(@($base) + @($cfg.oc_free_models) | Where-Object { $_ } | Select-Object -Unique)
    if ($avail.Count) { $pool = @($pool | Where-Object { $avail -contains $_ }) }
    if ($pool.Count) {
      $use = @{}; foreach ($m in $pool) { $use[$m] = 0 }
      foreach ($r in @(Get-ActiveTasks $orch $cfg)) { $mm = (Get-Meta $orch $r.Id).model; if ($use.ContainsKey("$mm")) { $use["$mm"]++ } }
      foreach ($t in $ocTasks) { if ($t.Model -and $use.ContainsKey($t.Model)) { $use[$t.Model]++ } }
      foreach ($t in @($ocTasks | Where-Object { -not $_.Model })) {
        $pick = $pool | Where-Object { $use[$_] -lt $PerModel } | Select-Object -First 1
        if (-not $pick) { $pick = $pool | Sort-Object { $use[$_] } | Select-Object -First 1 }
        $t.Model = $pick; $t.ModelWhy = if ($pick -eq $base) { 'default' } else { 'spread' }; $use[$pick]++
      }
    }
  }
}

function Get-DefaultModel([string]$a) {
  $v = if ($a -eq 'oc') { $cfg.oc_model } elseif ($a -eq 'agy') { $cfg.agy_model } elseif ($cfg.agents.$a) { $cfg.agents.$a.model }
  if ($v) { [string]$v }
}
''
($tasks | Format-Table @{ n = 'ID'; e = { $_.Id } }, @{ n = 'AGENT'; e = { $_.Agent } },
  @{ n = 'MODEL'; e = { if ($_.Model) { $_.Model + $(if ($_.ModelWhy -and $_.ModelWhy -ne 'brief') { " ($($_.ModelWhy))" } else { '' }) } else { $d = Get-DefaultModel $_.Agent; if ($d) { "$d (default)" } else { '(default)' } } } },
  @{ n = 'SCOPE'; e = { $s = $_.Scope -join ', '; if ($s.Length -gt 40) { $s.Substring(0, 37) + '...' } else { $s } } },
  @{ n = 'DEPENDS'; e = { $_.Deps -join ', ' } }, @{ n = 'WHY'; e = { $_.Why } } -AutoSize | Out-String).TrimEnd()
''
if ($problems.Count) {
  'NOT STARTED. Fix these first:'
  $problems | ForEach-Object { "  - $_" }
  if (-not $Plan) { throw "swarm refused: $($problems.Count) problem(s); nothing was dispatched." }
  return
}
if ($Plan) { "PLAN OK: $($tasks.Count) task(s). Run without -Plan to start them."; return }

$failed = 0
foreach ($t in $tasks) {
  $p = @{ Agent = $t.Agent; Id = $t.Id; Root = $Root; Worktree = [bool]$Worktree; ReadOnly = [bool]$t.ReadOnly; Strict = [bool]$Strict }
  if ($t.Model) { $p.Model = $t.Model }
  try { & "$PSScriptRoot/dispatch.ps1" @p }
  catch { "FAILED $($t.Id): $($_.Exception.Message)"; $failed++ }
}
''
"SWARM: $($tasks.Count - $failed) of $($tasks.Count) started or queued. Next: wait.ps1"
if ($failed) { exit 1 }
