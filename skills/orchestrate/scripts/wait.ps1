<#
Wait for tasks and print one compact block per finished task: result header + independent CHECK/SCOPE lines.
Prints only messages.md lines no earlier wait has shown (count kept in .orch/logs/messages.seen), then
regenerates the task table in .orch/board.md (board.ps1) before returning.
  -Ids a,b     task ids (default: every task still running, or finished but not yet checked)
  -Timeout s   seconds to wait (0 = report current state only). Default 900.
  -Any         return as soon as one task finishes, dies or stalls (lets the advisor react early)
  -NoRetry     don't auto re-dispatch dead workers
Dead workers (crashed, or silent longer than dead_minutes) are re-dispatched up to max_retries times.
Running/stalled tasks over their budget (brief "Budget:" line, or config budget_minutes/budget_tokens) are
cancelled, or downgraded once to the cheap model when budget_action is "downgrade".
#>
param([string[]]$Ids, [int]$Timeout = 900, [switch]$Any, [switch]$NoRetry, [string]$Root = (Get-Location).Path)
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$Root = (Resolve-Path $Root).Path
$orch = Join-Path $Root '.orch'

# Regenerate .orch/board.md once per wait (never let a board problem hide the task state).
function Update-Board {
  try { & "$PSScriptRoot/board.ps1" -Root $Root | Out-Null } catch { }
}

# Print only messages.md lines that earlier waits have not shown yet. The line count already shown is
# kept in .orch/logs/messages.seen, so a second wait does not repeat the same notes.
function Show-NewMessages {
  $msgs = Join-Path $orch 'messages.md'
  $seenFile = Join-Path $orch 'logs/messages.seen'
  $lines = @(Get-Content $msgs -ErrorAction SilentlyContinue)
  $seen = 0
  if (Test-Path $seenFile) {
    $v = Get-Content $seenFile -Raw -ErrorAction SilentlyContinue
    if ("$v" -match '^\s*(\d+)') { $seen = [int]$Matches[1] }
  }
  if ($seen -gt $lines.Count) { $seen = 0 }   # messages.md was shortened or rewritten
  $new = @()
  if ($lines.Count -gt $seen) { $new = @($lines[$seen..($lines.Count - 1)] | Where-Object { $_ -match '^\[' }) }
  if ($new.Count) {
    '-- recent messages:'
    $new | Select-Object -First 10
    if ($new.Count -gt 10) { "... $($new.Count - 10) more in .orch/messages.md" }
  }
  try {
    New-Item -ItemType Directory -Force (Split-Path $seenFile -Parent) | Out-Null
    Set-Content $seenFile $lines.Count -Encoding ascii
  } catch { }
}

# ---- budgets ----
# Parsed once per task and kept in memory. A bad Budget value is warned about once and then ignored
# (the config defaults still apply), because a typo in a brief must never break wait.
$script:budgetCache = @{}
$script:budgetWarned = @{}
$script:budgetDowngraded = @{}

function ConvertTo-BudgetNumber([string]$s) {
  try { return [double]::Parse($s, [Globalization.CultureInfo]::InvariantCulture) } catch { return $null }
}

function Format-BudgetNumber([double]$v) {
  if ($v -eq [math]::Floor($v)) { return ('{0:0}' -f $v) }
  ('{0:0.#}' -f $v)
}

# Budget for a task: "Budget: 20m, 300k" overrides the config defaults for the units it mentions.
# 0 means off. Returns Minutes/Tokens/Action (Action is cancel unless budget_action is downgrade).
function Get-TaskBudget([string]$id) {
  if ($script:budgetCache.ContainsKey($id)) { return $script:budgetCache[$id] }
  $min = 0.0; $tok = 0.0
  if ($cfg.PSObject.Properties['budget_minutes']) { try { $min = [double]$cfg.budget_minutes } catch { } }
  if ($cfg.PSObject.Properties['budget_tokens']) { try { $tok = [double]$cfg.budget_tokens } catch { } }
  $action = 'cancel'
  if ($cfg.PSObject.Properties['budget_action'] -and "$($cfg.budget_action)" -eq 'downgrade') { $action = 'downgrade' }
  $line = $null
  try { $line = Get-BriefField (Join-Path $orch "tasks/$id.md") 'Budget' } catch { $line = $null }
  if ($line) {
    $mm = [regex]::Match($line, '(?i)(\d+(?:\.\d+)?)\s*(?:m|min|mins|minute|minutes)\b')
    $kk = [regex]::Match($line, '(?i)(\d+(?:\.\d+)?)\s*k\b')
    if ($mm.Success -or $kk.Success) {
      # each unit named on the line overrides its config default; unnamed units keep the default
      if ($mm.Success) { $v = ConvertTo-BudgetNumber $mm.Groups[1].Value; if ($null -ne $v) { $min = $v } }
      if ($kk.Success) { $v = ConvertTo-BudgetNumber $kk.Groups[1].Value; if ($null -ne $v) { $tok = $v * 1000 } }
    } elseif (-not $script:budgetWarned.ContainsKey($id)) {
      Write-Warning "task ${id}: ignoring invalid Budget value '$line'"
      $script:budgetWarned[$id] = 1
    }
  }
  $b = [pscustomobject]@{ Minutes = $min; Tokens = $tok; Action = $action }
  $script:budgetCache[$id] = $b
  return $b
}

# Text for "OVER BUDGET (<what>)" when a task is over time and/or tokens, else $null.
# Tokens are skipped when the worker does not report them (found = false).
function Get-OverBudgetWhat([string]$id, $st, $b) {
  $parts = New-Object System.Collections.ArrayList
  if ($b.Minutes -gt 0 -and $st.Started) {
    $mins = ((Get-Date) - $st.Started).TotalMinutes
    if ($mins -ge $b.Minutes) {
      [void]$parts.Add("time $(Format-BudgetNumber $mins)m > $(Format-BudgetNumber $b.Minutes)m")
    }
  }
  if ($b.Tokens -gt 0) {
    $tk = $null
    try {
      if ($st.Meta -and $st.Meta.conv) { $tk = Get-AgyTokens $orch $st.Meta $cfg }
      else { $tk = Get-LogTokens (Join-Path $orch "logs/$id.log") }
    } catch { $tk = $null }
    if ($tk -and $tk.found) {
      $used = [double]$tk.input + [double]$tk.output
      if ($used -ge $b.Tokens) {
        [void]$parts.Add("tokens $(Format-BudgetNumber ($used / 1000))k > $(Format-BudgetNumber ($b.Tokens / 1000))k")
      }
    }
  }
  if ($parts.Count) { return ($parts -join '; ') }
  return $null
}

if (-not (Test-Path "$orch/tasks")) { 'No .orch/tasks in this project.'; Update-Board; return }
if (-not $Ids) {
  $Ids = Get-AllTasks $orch $cfg | Where-Object {
    $_.State -in 'running', 'stalled', 'dead' -or ($_.Meta -and $_.State -ne 'cancelled' -and -not (Test-Path "$orch/results/$($_.Id).check"))
  } | ForEach-Object Id
}
$Ids = @($Ids | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if (-not $Ids.Count) { 'Nothing to wait for.'; Update-Board; return }

function Show-Result([string]$id, $st) {
  $res = Join-Path $orch "results/$id.md"
  "== $id [$($st.Agent) $($st.Model)] $($st.State.ToUpper())"
  $lines = @(Get-Content $res -ErrorAction SilentlyContinue)
  $lines | Select-Object -First 40 | Where-Object { $_ -match '^(SUMMARY|FILES):' } |
    ForEach-Object { if ($_.Length -gt 600) { $_.Substring(0, 600) + '...' } else { $_ } }
  # NOTES may run over several lines: print the NOTES line plus the lines that follow it.
  $ni = -1
  for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match '^NOTES:' -and $lines[$i] -notmatch '^NOTES:\s*none\s*$') { $ni = $i; break }
  }
  if ($ni -ge 0) {
    $cont = New-Object System.Collections.ArrayList
    for ($j = $ni + 1; $j -lt $lines.Count; $j++) {
      if ($lines[$j] -match '^\s*$') {
        $next = $null
        for ($k = $j + 1; $k -lt $lines.Count; $k++) { if ($lines[$k] -notmatch '^\s*$') { $next = $lines[$k]; break } }
        if (-not $next -or $next -match '^([A-Z][A-Z0-9 _-]{0,24}:|#)') { break }
      }
      [void]$cont.Add($lines[$j])
    }
    $head = $lines[$ni]
    if ($head.Length -gt 300) { $head = $head.Substring(0, 300) + '...' }
    $head
    $cont | Select-Object -First 20 | ForEach-Object { if ($_.Length -gt 300) { $_.Substring(0, 300) + '...' } else { $_ } }
    if ($cont.Count -gt 20) { "... ($($cont.Count - 20) more lines in .orch/results/$id.md)" }
  }
  if ($st.State -ne 'cancelled') {
    $chk = Join-Path $orch "results/$id.check"
    # re-verify when the result was rewritten after the last check (a stale check would describe the old result)
    $stale = -not (Test-Path $chk) -or ((Test-Path $res) -and (Get-Item $res).LastWriteTimeUtc -gt (Get-Item $chk).LastWriteTimeUtc)
    if ($stale) { & "$PSScriptRoot/verify.ps1" -Id $id -Root $Root } else { Get-Content $chk }
  }
}

$deadline = (Get-Date).AddSeconds($Timeout)
$done = @{}; $warned = @{}; $events = 0
while ($true) {
  foreach ($id in $Ids) {
    if ($done[$id]) { continue }
    $st = Get-TaskState $orch $id $cfg
    if ($st.State -in 'running', 'stalled') {
      $b = $null
      try { $b = Get-TaskBudget $id } catch { $b = $null }
      if ($b -and ($b.Minutes -gt 0 -or $b.Tokens -gt 0)) {
        $what = $null
        try { $what = Get-OverBudgetWhat $id $st $b } catch { $what = $null }
        if ($what) {
          $already = [bool]$script:budgetDowngraded[$id]
          if (-not $already -and $st.Meta -and $st.Meta.PSObject.Properties['downgraded']) { $already = [bool]$st.Meta.downgraded }
          $act = $b.Action
          if ($act -eq 'downgrade' -and $already) { $act = 'cancel' }
          "== $id OVER BUDGET ($what) -> $act"
          Write-Event $orch @{ ev = 'budget'; id = $id; what = $what; action = $act }
          $events++
          $cancelled = $false
          try {
            & "$PSScriptRoot/cancel.ps1" -Id $id -Root $Root -Reason "over budget: $what" | Out-Null
            $cancelled = $true
          } catch { "!! $id over-budget cancel failed: $($_.Exception.Message)" }
          $redispatched = $false
          if ($act -eq 'downgrade' -and $cancelled) {
            $m0 = $st.Meta
            try {
              $dout = & "$PSScriptRoot/dispatch.ps1" -Agent $m0.agent -Id $id -Model cheap -Root $Root -Force -Retry `
                -Worktree:([bool]$m0.worktree) -ReadOnly:([bool]$m0.readonly) 2>&1
              if ($dout) { $dout | ForEach-Object { "$_" } }
              $redispatched = $true
              $script:budgetDowngraded[$id] = 1
              try {
                $m1 = Get-Meta $orch $id
                if ($m1) { $m1 | Add-Member -NotePropertyName downgraded -NotePropertyValue $true -Force; Save-Meta $orch $m1 }
              } catch { Write-Warning "task ${id}: could not mark the re-dispatched meta as downgraded: $($_.Exception.Message)" }
            } catch { "!! $id over-budget re-dispatch failed: $($_.Exception.Message)" }
          }
          if (-not $redispatched) {
            $st2 = $null
            try { $st2 = Get-TaskState $orch $id $cfg } catch { }
            if ($st2 -and $st2.State -eq 'cancelled') { Show-Result $id $st2 }
            $done[$id] = 1
          }
          continue
        }
      }
    }
    switch ($st.State) {
      { $_ -in 'done', 'blocked', 'failed', 'cancelled' } { Show-Result $id $st; $done[$id] = 1; $events++ }
      'dead' {
        $m = $st.Meta
        if (-not $NoRetry -and [int]$m.retries -lt [int]$cfg.max_retries) {
          $model = if ($m.model -and $m.model -ne '(agent default)') { $m.model } else { '' }
          "== $id [$($m.agent)] DEAD (idle $($st.IdleMin)m) -> retry $([int]$m.retries + 1)/$($cfg.max_retries)"
          Get-LogTail (Join-Path $orch "logs/$id.log") 3 | ForEach-Object { "   $_" }
          try { & "$PSScriptRoot/dispatch.ps1" -Agent $m.agent -Id $id -Model $model -Root $Root -Force -Retry -Worktree:([bool]$m.worktree) -ReadOnly:([bool]$m.readonly) }
          catch { "   retry failed: $($_.Exception.Message)"; $done[$id] = 1 }
        } else {
          "== $id [$($m.agent) $($m.model)] DEAD (no result; idle $($st.IdleMin)m). Log tail:"
          Get-LogTail (Join-Path $orch "logs/$id.log") 6 | ForEach-Object { "   $_" }
          Write-Event $orch @{ ev = 'dead'; id = $id }
          $done[$id] = 1
        }
        $events++
      }
      'stalled' {
        if (-not $warned[$id]) { "!! $id [$($st.Agent)] stalled: no activity for $($st.IdleMin)m (still alive). Consider cancel.ps1 -Id $id"; $warned[$id] = 1; $events++ }
      }
      'pending' { "?? $id was never dispatched"; $done[$id] = 1 }
    }
  }
  $left = @($Ids | Where-Object { -not $done[$_] })
  if (-not $left.Count -or ($Any -and $events) -or (Get-Date) -ge $deadline) { break }
  Start-Sleep 5
}
if ($left.Count) { "PENDING: " + (($left | ForEach-Object { $s = Get-TaskState $orch $_ $cfg; "$_ ($($s.State), idle $($s.IdleMin)m)" }) -join ', ') }
Update-Board
Show-NewMessages
