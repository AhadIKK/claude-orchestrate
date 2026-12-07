<#
Generate a self-contained HTML dashboard at .orch/dashboard.html for orchestrated runs.
  -Root dir   project root (default: current directory)
  -Watch      regenerate .orch/dashboard.html every 5 seconds until Ctrl+C
  -Open       open .orch/dashboard.html in the default browser
#>
param(
  [string]$Root = (Get-Location).Path,
  [switch]$Watch,
  [switch]$Open,
  [int]$Every = 5
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$Root = (Resolve-Path $Root).Path
$orch = Join-Path $Root '.orch'
if (-not (Test-Path $orch)) { New-Item -ItemType Directory -Force $orch | Out-Null }

function Escape-Html($v) {
  if ($null -eq $v) { return '' }
  $s = "$v"
  $s.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;').Replace("'", '&#39;')
}

function Read-CheckInfo([string]$orchDir, [string]$id) {
  $f = Join-Path $orchDir "results/$id.check"
  $res = [ordered]@{
    CheckText = '-'; CheckKind = 'muted'
    ScopeText = '-'; ScopeKind = 'muted'
  }
  if (-not (Test-Path -LiteralPath $f)) { return [pscustomobject]$res }
  $lines = @(Get-Content -LiteralPath $f -Encoding utf8 -ErrorAction SilentlyContinue)
  $chkLine = $lines | Where-Object { $_ -match '^CHECK:' } | Select-Object -First 1
  if ($chkLine) {
    $ct = ($chkLine -replace '^CHECK:\s*', '').Trim()
    if ($ct) {
      $res.CheckText = $ct
      if ($ct -match '^pass\b') { $res.CheckKind = 'ok' }
      elseif ($ct -match '^FAIL\b') { $res.CheckKind = 'fail' }
      elseif ($ct -match '^(none|skipped)\b') { $res.CheckKind = 'muted' }
    }
  }
  $scpLine = $lines | Where-Object { $_ -match '^SCOPE:' } | Select-Object -First 1
  if ($scpLine) {
    $st = ($scpLine -replace '^SCOPE:\s*', '').Trim()
    if ($st) {
      $res.ScopeText = $st
      if ($st -match '^ok\b') { $res.ScopeKind = 'ok' }
      elseif ($st -match '^(OUTSIDE|VIOLATION)\b') { $res.ScopeKind = 'fail' }
      elseif ($st -match '^unknown\b') { $res.ScopeKind = 'warn' }
    }
  }
  [pscustomobject]$res
}

function Format-Int([int64]$n) {
  $n.ToString('N0', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-RecentEvents([string]$orchDir, [int]$count = 30) {
  $evPath = Join-Path $orchDir 'events.jsonl'
  if (-not (Test-Path -LiteralPath $evPath)) { return @() }
  $lines = @(Get-Content -LiteralPath $evPath -Tail $count -Encoding utf8 -ErrorAction SilentlyContinue | Where-Object { $_ -and $_.Trim() })
  if (-not $lines.Count) { return @() }
  [array]::Reverse($lines)
  $items = New-Object System.Collections.ArrayList
  foreach ($l in $lines) {
    $timeShort = ''; $timeFull = ''; $evName = 'raw'; $taskId = ''; $detail = ''
    try {
      $j = $l | ConvertFrom-Json
      if ($j.t) {
        $timeFull = "$($j.t)"
        try { $timeShort = ([datetime]$j.t).ToString('HH:mm:ss') } catch { $timeShort = $timeFull }
      }
      if ($j.ev) { $evName = "$($j.ev)" } else { $evName = 'event' }
      if ($j.id) { $taskId = "$($j.id)" }
      $parts = New-Object System.Collections.ArrayList
      foreach ($p in $j.PSObject.Properties) {
        if ($p.Name -in 't', 'ev', 'id') { continue }
        $val = if ($p.Value -is [bool]) {
          if ($p.Value) { 'true' } else { 'false' }
        } elseif ($p.Value -is [pscustomobject] -or $p.Value -is [System.Collections.IDictionary] -or ($p.Value -is [System.Array])) {
          $p.Value | ConvertTo-Json -Compress
        } else {
          "$($p.Value)"
        }
        if ($val -ne '') { [void]$parts.Add("$($p.Name)=$val") }
      }
      $detail = $parts -join ' · '
    } catch {
      $detail = $l
    }
    [void]$items.Add([pscustomobject]@{
      TimeShort = $timeShort; TimeFull = $timeFull; Event = $evName; Id = $taskId; Detail = $detail
    })
  }
  @($items)
}

function Get-UnseenMessages([string]$orchDir) {
  $msgsPath = Join-Path $orchDir 'messages.md'
  $seenFile = Join-Path $orchDir 'logs/messages.seen'
  $seen = 0
  if (Test-Path -LiteralPath $seenFile) {
    $v = Get-Content -LiteralPath $seenFile -Raw -ErrorAction SilentlyContinue
    if ("$v" -match '^\s*(\d+)') { $seen = [int]$Matches[1] }
  }
  $lines = if (Test-Path -LiteralPath $msgsPath) { @(Get-Content -LiteralPath $msgsPath -Encoding utf8 -ErrorAction SilentlyContinue) } else { @() }
  if ($seen -gt $lines.Count) { $seen = 0 }
  $unseen = @()
  if ($lines.Count -gt $seen) {
    $unseen = @($lines[$seen..($lines.Count - 1)] | Where-Object { $_ -and $_.Trim() -and $_ -notmatch '^\s*#\s*messages\.md\s*$' })
  }
  [pscustomobject]@{ Seen = $seen; Total = $lines.Count; Unseen = $unseen }
}

function Write-AtomicUtf8([string]$path, [string]$content) {
  $tmp = "$path.$PID.tmp"
  [IO.File]::WriteAllText($tmp, $content, (New-Object System.Text.UTF8Encoding($false)))
  for ($i = 0; $i -lt 20; $i++) {
    try {
      if (Test-Path -LiteralPath $path) { [IO.File]::Replace($tmp, $path, [NullString]::Value) }
      else { [IO.File]::Move($tmp, $path) }
      return
    } catch { Start-Sleep -Milliseconds 50 }
  }
  Move-Item -LiteralPath $tmp -Destination $path -Force
}

function Open-Dashboard([string]$path) {
  $isMac = Get-Variable -Name IsMacOS -ValueOnly -ErrorAction SilentlyContinue
  if ($script:OnWindows) {
    Start-Process $path
  } elseif ($isMac) {
    & open $path
  } else {
    & xdg-open $path
  }
}

function Build-Dashboard([string]$rootDir, [string]$orchDir, $config, [string]$outPath) {
  $tasks = @(Get-AllTasks $orchDir $config)
  $cRunning = @($tasks | Where-Object { $_.State -eq 'running' }).Count
  $cStalled = @($tasks | Where-Object { $_.State -eq 'stalled' }).Count
  $cDone = @($tasks | Where-Object { $_.State -eq 'done' }).Count
  $cFailedBlocked = @($tasks | Where-Object { $_.State -in 'failed', 'blocked' }).Count
  $cDead = @($tasks | Where-Object { $_.State -eq 'dead' }).Count
  $cCancelled = @($tasks | Where-Object { $_.State -eq 'cancelled' }).Count
  $cQueued = @($tasks | Where-Object { $_.State -in 'queued', 'pending' }).Count

  $taskRowsHtml = New-Object System.Text.StringBuilder
  $agents = [ordered]@{}

  foreach ($t in $tasks) {
    $id = "$($t.Id)"
    $agent = if ($t.Agent) { "$($t.Agent)" } else { '-' }
    $model = if ($t.Model) { "$($t.Model)" } else { '-' }
    $state = if ($t.State) { "$($t.State)" } else { 'pending' }
    $idle = if ($state -in 'running', 'stalled', 'dead') { "$($t.IdleMin)m" } else { '-' }
    $chk = Read-CheckInfo $orchDir $id
    $scopeArr = @(Get-TaskScope $orchDir $id $t.Meta | Where-Object { $_ })
    $scopeText = if ($scopeArr.Count) { $scopeArr -join ', ' } else { '-' }
    $wtText = if ($t.Meta -and $t.Meta.worktree) {
      if ($t.Meta.branch) { "yes ($($t.Meta.branch))" } else { 'yes' }
    } else { 'no' }

    $stateClass = switch ($state) {
      'running'   { 'st-running' }
      'stalled'   { 'st-stalled' }
      'done'      { 'st-done' }
      'failed'    { 'st-fail' }
      'blocked'   { 'st-fail' }
      'dead'      { 'st-dead' }
      'cancelled' { 'st-cancelled' }
      default     { 'st-queued' }
    }
    $filterState = if ($state -in 'failed', 'blocked') { 'failed-blocked' } elseif ($state -in 'queued', 'pending') { 'queued' } else { $state }

    [void]$taskRowsHtml.AppendLine("<tr data-state=`"$(Escape-Html $filterState)`">")
    [void]$taskRowsHtml.AppendLine("  <td data-label=`"ID`" class=`"mono strong`">$(Escape-Html $id)</td>")
    [void]$taskRowsHtml.AppendLine("  <td data-label=`"Agent`">$(Escape-Html $agent)</td>")
    [void]$taskRowsHtml.AppendLine("  <td data-label=`"Model`" class=`"mono muted`">$(Escape-Html $model)</td>")
    [void]$taskRowsHtml.AppendLine("  <td data-label=`"State`"><span class=`"badge $stateClass`">$(Escape-Html $state)</span></td>")
    [void]$taskRowsHtml.AppendLine("  <td data-label=`"Idle (min)`" class=`"mono num`">$(Escape-Html $idle)</td>")
    [void]$taskRowsHtml.AppendLine("  <td data-label=`"Check`"><span class=`"pill pill-$($chk.CheckKind)`">$(Escape-Html $chk.CheckText)</span></td>")
    [void]$taskRowsHtml.AppendLine("  <td data-label=`"Scope Result`"><span class=`"pill pill-$($chk.ScopeKind)`">$(Escape-Html $chk.ScopeText)</span></td>")
    [void]$taskRowsHtml.AppendLine("  <td data-label=`"Scope`" class=`"mono wrap`">$(Escape-Html $scopeText)</td>")
    [void]$taskRowsHtml.AppendLine("  <td data-label=`"Worktree`" class=`"mono`">$(Escape-Html $wtText)</td>")
    [void]$taskRowsHtml.AppendLine('</tr>')

    if ($t.Meta) {
      $agKey = if ($t.Agent) { "$($t.Agent)" } else { '(unknown)' }
      if (-not $agents.Contains($agKey)) {
        $agents[$agKey] = [ordered]@{
          Tasks = 0; Done = 0; Checked = 0; Pass = 0; Minutes = 0.0
          HasTok = $false; InTok = [int64]0; OutTok = [int64]0; CacheTok = [int64]0; Cost = 0.0
        }
      }
      $ag = $agents[$agKey]
      $ag.Tasks++
      if ($state -eq 'done') { $ag.Done++ }
      if ($chk.CheckKind -eq 'ok') { $ag.Pass++; $ag.Checked++ }
      elseif ($chk.CheckKind -eq 'fail') { $ag.Checked++ }

      $resFile = Join-Path $orchDir "results/$id.md"
      $end = if (Test-Path -LiteralPath $resFile) { (Get-Item -LiteralPath $resFile).LastWriteTime } elseif ($state -eq 'dead') { Get-LastActivity $orchDir $t.Meta $config } else { Get-Date }
      if ($t.Started) {
        $mins = ($end - $t.Started).TotalMinutes
        if ($mins -gt 0) { $ag.Minutes += $mins }
      }

      try {
        $tok = if ($t.Meta.conv) { Get-AgyTokens $orchDir $t.Meta $config } else { Get-LogTokens (Join-Path $orchDir "logs/$id.log") }
        if ($tok -and $tok.found) {
          $ag.HasTok = $true
          $ag.InTok += [int64]$tok.input
          $ag.OutTok += [int64]$tok.output
          $ag.CacheTok += [int64]$tok.cache_read
          $ag.Cost += [double]$tok.cost
        }
      } catch { }
    }
  }

  $agentRowsHtml = New-Object System.Text.StringBuilder
  foreach ($k in $agents.Keys) {
    $ag = $agents[$k]
    $rateText = if ($ag.Checked -gt 0) {
      $pct = [math]::Round((100.0 * $ag.Pass) / $ag.Checked)
      "$($ag.Pass)/$($ag.Checked) ($pct%)"
    } else { 'n/a' }
    $minText = [string]([math]::Round($ag.Minutes, 1)) + 'm'
    $tokText = if ($ag.HasTok) {
      $tot = Format-Int ($ag.InTok + $ag.OutTok)
      $sub = "in $(Format-Int $ag.InTok) / out $(Format-Int $ag.OutTok)"
      if ($ag.CacheTok -gt 0) { $sub += " / cache $(Format-Int $ag.CacheTok)" }
      if ($ag.Cost -gt 0) { $sub += (' / ${0:N4}' -f $ag.Cost) }
      "<span class=`"mono strong`">$(Escape-Html $tot)</span><div class=`"sub`">$(Escape-Html $sub)</div>"
    } else { '<span class="muted">n/a</span>' }

    [void]$agentRowsHtml.AppendLine('<tr>')
    [void]$agentRowsHtml.AppendLine("  <td data-label=`"Agent`" class=`"strong`">$(Escape-Html $k)</td>")
    [void]$agentRowsHtml.AppendLine("  <td data-label=`"Tasks`" class=`"mono num`">$($ag.Tasks) <span class=`"muted`">($($ag.Done) done)</span></td>")
    [void]$agentRowsHtml.AppendLine("  <td data-label=`"Check Pass Rate`" class=`"mono`">$(Escape-Html $rateText)</td>")
    [void]$agentRowsHtml.AppendLine("  <td data-label=`"Worker Minutes`" class=`"mono num`">$(Escape-Html $minText)</td>")
    [void]$agentRowsHtml.AppendLine("  <td data-label=`"Tokens`">$tokText</td>")
    [void]$agentRowsHtml.AppendLine('</tr>')
  }

  $events = @(Get-RecentEvents $orchDir 30)
  $eventsHtml = New-Object System.Text.StringBuilder
  if ($events.Count) {
    foreach ($ev in $events) {
      $evClass = switch ($ev.Event) {
        'dispatch'    { 'ev-dispatch' }
        'verify'      { 'ev-verify' }
        'worker_exit' { 'ev-exit' }
        'cancel'      { 'ev-cancel' }
        'dead'        { 'ev-dead' }
        default       { 'ev-other' }
      }
      [void]$eventsHtml.AppendLine('<li class="ev-item">')
      [void]$eventsHtml.AppendLine("  <span class=`"mono muted ev-time`" title=`"$(Escape-Html $ev.TimeFull)`">$(Escape-Html $ev.TimeShort)</span>")
      [void]$eventsHtml.AppendLine("  <span class=`"badge $evClass`">$(Escape-Html $ev.Event)</span>")
      if ($ev.Id) { [void]$eventsHtml.AppendLine("  <span class=`"mono strong`">$(Escape-Html $ev.Id)</span>") }
      if ($ev.Detail) { [void]$eventsHtml.AppendLine("  <span class=`"ev-detail`">$(Escape-Html $ev.Detail)</span>") }
      [void]$eventsHtml.AppendLine('</li>')
    }
  } else {
    [void]$eventsHtml.AppendLine('<li class="empty">No events yet.</li>')
  }

  $msgInfo = Get-UnseenMessages $orchDir
  $msgsHtml = New-Object System.Text.StringBuilder
  if ($msgInfo.Unseen.Count) {
    foreach ($m in $msgInfo.Unseen) {
      [void]$msgsHtml.AppendLine("  <li class=`"msg-item mono`">$(Escape-Html $m)</li>")
    }
  } else {
    [void]$msgsHtml.AppendLine("  <li class=`"empty`">No unseen messages (seen up to line $($msgInfo.Seen)).</li>")
  }

  $queuedCard = if ($cQueued -gt 0) {
    "<button type=`"button`" class=`"card card-queued`" data-filter=`"queued`"><span class=`"card-label`">Queued</span><span class=`"card-value`">$cQueued</span></button>"
  } else { '' }

  $repoName = Split-Path $rootDir -Leaf
  $updated = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
  $taskTableBody = if ($tasks.Count) { $taskRowsHtml.ToString() } else { '<tr><td colspan="9" class="empty">No tasks yet.</td></tr>' }
  $agentTableBody = if ($agents.Count) { $agentRowsHtml.ToString() } else { '<tr><td colspan="5" class="empty">No dispatched tasks yet.</td></tr>' }

  $html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="refresh" content="5">
<title>Orchestrate Dashboard - $(Escape-Html $repoName)</title>
<style>
:root {
  --bg: #f6f8fa;
  --surface: #ffffff;
  --surface-alt: #f0f3f7;
  --border: #d8dee6;
  --text: #161b22;
  --muted: #59636e;
  --accent: #2563eb;
  --ok: #15803d;
  --ok-bg: #dcfce7;
  --warn: #b45309;
  --warn-bg: #fef3c7;
  --fail: #b91c1c;
  --fail-bg: #fee2e2;
  --dead: #7f1d1d;
  --dead-bg: #fecaca;
  --run: #1d4ed8;
  --run-bg: #dbeafe;
  --cancel: #475569;
  --cancel-bg: #e2e8f0;
  --queue: #6d28d9;
  --queue-bg: #ede9fe;
  --shadow: 0 1px 2px rgba(15, 23, 42, 0.06);
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #0d1117;
    --surface: #161b22;
    --surface-alt: #1c222b;
    --border: #30363d;
    --text: #e6edf3;
    --muted: #8b949e;
    --accent: #60a5fa;
    --ok: #4ade80;
    --ok-bg: rgba(34, 197, 94, 0.16);
    --warn: #fbbf24;
    --warn-bg: rgba(245, 158, 11, 0.18);
    --fail: #f87171;
    --fail-bg: rgba(239, 68, 68, 0.18);
    --dead: #fca5a5;
    --dead-bg: rgba(153, 27, 27, 0.35);
    --run: #60a5fa;
    --run-bg: rgba(59, 130, 246, 0.2);
    --cancel: #94a3b8;
    --cancel-bg: rgba(148, 163, 184, 0.16);
    --queue: #a78bfa;
    --queue-bg: rgba(139, 92, 246, 0.2);
    --shadow: 0 1px 2px rgba(0, 0, 0, 0.35);
  }
}
* { box-sizing: border-box; }
body {
  margin: 0;
  background: var(--bg);
  color: var(--text);
  font-family: system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  font-size: 14px;
  line-height: 1.45;
}
.wrap { max-width: 1400px; margin: 0 auto; padding: 20px; }
header {
  display: flex;
  flex-wrap: wrap;
  align-items: baseline;
  justify-content: space-between;
  gap: 8px 16px;
  margin-bottom: 16px;
}
h1 { margin: 0; font-size: 20px; font-weight: 700; letter-spacing: -0.01em; }
h2 { margin: 0 0 10px 0; font-size: 15px; font-weight: 650; }
.meta-bar { display: flex; flex-wrap: wrap; gap: 12px; color: var(--muted); font-size: 12px; }
.mono { font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; font-size: 12.5px; }
.strong { font-weight: 600; }
.muted { color: var(--muted); }
.num { text-align: right; white-space: nowrap; }
.wrap-text, .wrap { word-break: break-word; }
.sub { font-size: 11px; color: var(--muted); margin-top: 2px; }

.cards {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(125px, 1fr));
  gap: 10px;
  margin-bottom: 18px;
}
.card {
  appearance: none;
  border: 1px solid var(--border);
  background: var(--surface);
  color: var(--text);
  border-radius: 8px;
  padding: 10px 12px;
  text-align: left;
  cursor: pointer;
  box-shadow: var(--shadow);
  display: flex;
  flex-direction: column;
  gap: 4px;
  border-top: 3px solid var(--border);
}
.card.active { outline: 2px solid var(--accent); outline-offset: 1px; }
.card-label { font-size: 11.5px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.04em; font-weight: 600; }
.card-value { font-size: 22px; font-weight: 700; font-variant-numeric: tabular-nums; }
.card-running { border-top-color: var(--run); }
.card-stalled { border-top-color: var(--warn); }
.card-done { border-top-color: var(--ok); }
.card-fail { border-top-color: var(--fail); }
.card-dead { border-top-color: var(--dead); }
.card-cancelled { border-top-color: var(--cancel); }
.card-queued { border-top-color: var(--queue); }

.panel {
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: 8px;
  padding: 14px 16px;
  box-shadow: var(--shadow);
  margin-bottom: 16px;
}
.panel-head {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  margin-bottom: 10px;
}
.panel-head h2 { margin: 0; }
.search {
  border: 1px solid var(--border);
  background: var(--bg);
  color: var(--text);
  border-radius: 6px;
  padding: 5px 10px;
  font-size: 13px;
  min-width: 200px;
}

.table-wrap { overflow-x: auto; }
table { width: 100%; border-collapse: collapse; }
th, td {
  padding: 8px 10px;
  border-bottom: 1px solid var(--border);
  text-align: left;
  vertical-align: top;
}
th {
  font-size: 11.5px;
  text-transform: uppercase;
  letter-spacing: 0.03em;
  color: var(--muted);
  background: var(--surface-alt);
  white-space: nowrap;
}
tbody tr:hover { background: var(--surface-alt); }
tbody tr.hidden { display: none; }

.badge, .pill {
  display: inline-block;
  padding: 2px 8px;
  border-radius: 999px;
  font-size: 12px;
  font-weight: 600;
  line-height: 1.35;
}
.pill { border-radius: 6px; font-weight: 500; font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; font-size: 12px; word-break: break-word; }
.st-running { color: var(--run); background: var(--run-bg); }
.st-stalled, .pill-warn { color: var(--warn); background: var(--warn-bg); }
.st-done, .pill-ok { color: var(--ok); background: var(--ok-bg); }
.st-fail, .pill-fail { color: var(--fail); background: var(--fail-bg); }
.st-dead { color: var(--dead); background: var(--dead-bg); }
.st-cancelled, .pill-muted { color: var(--cancel); background: var(--cancel-bg); }
.st-queued { color: var(--queue); background: var(--queue-bg); }

.ev-dispatch { color: var(--run); background: var(--run-bg); }
.ev-verify { color: var(--ok); background: var(--ok-bg); }
.ev-exit { color: var(--queue); background: var(--queue-bg); }
.ev-cancel { color: var(--warn); background: var(--warn-bg); }
.ev-dead { color: var(--fail); background: var(--fail-bg); }
.ev-other { color: var(--cancel); background: var(--cancel-bg); }

.grid-2 {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 16px;
}
.list { list-style: none; margin: 0; padding: 0; max-height: 420px; overflow-y: auto; }
.ev-item, .msg-item {
  padding: 6px 0;
  border-bottom: 1px solid var(--border);
  display: flex;
  flex-wrap: wrap;
  align-items: baseline;
  gap: 6px 8px;
}
.ev-item:last-child, .msg-item:last-child { border-bottom: none; }
.ev-time { flex-shrink: 0; }
.ev-detail { color: var(--muted); word-break: break-word; }
.msg-item { display: block; white-space: pre-wrap; word-break: break-word; }
.empty { color: var(--muted); padding: 10px 0; text-align: center; }

@media (max-width: 960px) {
  .grid-2 { grid-template-columns: 1fr; }
}
@media (max-width: 760px) {
  .wrap { padding: 12px; }
  .search { width: 100%; min-width: 0; }
  table, thead, tbody, tr, td { display: block; width: 100%; }
  thead { display: none; }
  tbody tr {
    border: 1px solid var(--border);
    border-radius: 8px;
    padding: 8px 10px;
    margin-bottom: 10px;
    background: var(--surface-alt);
  }
  td {
    border-bottom: 1px solid var(--border);
    padding: 5px 0;
    display: flex;
    justify-content: space-between;
    align-items: flex-start;
    gap: 10px;
    text-align: right;
  }
  td:last-child { border-bottom: none; }
  td::before {
    content: attr(data-label);
    font-weight: 600;
    color: var(--muted);
    font-size: 11.5px;
    text-transform: uppercase;
    text-align: left;
    flex-shrink: 0;
  }
  td.empty { display: block; text-align: center; }
  td.empty::before { content: none; }
}
</style>
</head>
<body>
<div class="wrap">
  <header>
    <h1>Orchestrate Dashboard &middot; $(Escape-Html $repoName)</h1>
    <div class="meta-bar">
      <span class="mono">$(Escape-Html ($rootDir.Replace('\', '/')))</span>
      <span>Updated $(Escape-Html $updated)</span>
      <span>Auto-refresh 5s</span>
    </div>
  </header>

  <section class="cards" aria-label="Summary counters">
    <button type="button" class="card card-running" data-filter="running"><span class="card-label">Running</span><span class="card-value">$cRunning</span></button>
    <button type="button" class="card card-stalled" data-filter="stalled"><span class="card-label">Stalled</span><span class="card-value">$cStalled</span></button>
    <button type="button" class="card card-done" data-filter="done"><span class="card-label">Done</span><span class="card-value">$cDone</span></button>
    <button type="button" class="card card-fail" data-filter="failed-blocked"><span class="card-label">Failed / Blocked</span><span class="card-value">$cFailedBlocked</span></button>
    <button type="button" class="card card-dead" data-filter="dead"><span class="card-label">Dead</span><span class="card-value">$cDead</span></button>
    <button type="button" class="card card-cancelled" data-filter="cancelled"><span class="card-label">Cancelled</span><span class="card-value">$cCancelled</span></button>
    $queuedCard
  </section>

  <section class="panel" aria-label="Tasks">
    <div class="panel-head">
      <h2>Tasks ($($tasks.Count))</h2>
      <input id="task-search" class="search" type="search" placeholder="Filter tasks by id, agent, scope..." aria-label="Filter tasks">
    </div>
    <div class="table-wrap">
      <table id="tasks-table">
        <thead>
          <tr>
            <th>ID</th>
            <th>Agent</th>
            <th>Model</th>
            <th>State</th>
            <th>Idle (min)</th>
            <th>Check</th>
            <th>Scope Result</th>
            <th>Scope</th>
            <th>Worktree</th>
          </tr>
        </thead>
        <tbody>
$taskTableBody
        </tbody>
      </table>
    </div>
  </section>

  <div class="grid-2">
    <section class="panel" aria-label="Per-agent summary">
      <div class="panel-head">
        <h2>Per-Agent Summary</h2>
      </div>
      <div class="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Agent</th>
              <th>Tasks</th>
              <th>Check Pass Rate</th>
              <th>Worker Minutes</th>
              <th>Tokens</th>
            </tr>
          </thead>
          <tbody>
$agentTableBody
          </tbody>
        </table>
      </div>
    </section>

    <section class="panel" aria-label="Unseen messages">
      <div class="panel-head">
        <h2>Unseen Messages ($($msgInfo.Unseen.Count))</h2>
        <span class="sub">messages.md tail after line $($msgInfo.Seen)</span>
      </div>
      <ul class="list">
$msgsHtml
      </ul>
    </section>
  </div>

  <section class="panel" aria-label="Recent events">
    <div class="panel-head">
      <h2>Last $($events.Count) Events</h2>
      <span class="sub">.orch/events.jsonl (newest first)</span>
    </div>
    <ul class="list">
$eventsHtml
    </ul>
  </section>
</div>
<script>
(function () {
  var rows = document.querySelectorAll('#tasks-table tbody tr[data-state]');
  var cards = document.querySelectorAll('.cards .card[data-filter]');
  var search = document.getElementById('task-search');
  var stateFilter = '';
  var textFilter = '';
  try {
    stateFilter = sessionStorage.getItem('orch_dash_state') || '';
    textFilter = sessionStorage.getItem('orch_dash_text') || '';
  } catch (e) {}
  if (search && textFilter) search.value = textFilter;

  function saveState() {
    try {
      sessionStorage.setItem('orch_dash_state', stateFilter);
      if (search) sessionStorage.setItem('orch_dash_text', search.value);
    } catch (e) {}
  }

  function apply() {
    var q = (search ? search.value : '').trim().toLowerCase();
    for (var i = 0; i < cards.length; i++) {
      cards[i].classList.toggle('active', cards[i].getAttribute('data-filter') === stateFilter);
    }
    for (var j = 0; j < rows.length; j++) {
      var r = rows[j];
      var matchState = !stateFilter || r.getAttribute('data-state') === stateFilter;
      var matchText = !q || r.textContent.toLowerCase().indexOf(q) !== -1;
      r.classList.toggle('hidden', !(matchState && matchText));
    }
  }

  for (var i = 0; i < cards.length; i++) {
    cards[i].addEventListener('click', function () {
      var f = this.getAttribute('data-filter');
      stateFilter = (stateFilter === f) ? '' : f;
      saveState();
      apply();
    });
  }
  if (search) {
    search.addEventListener('input', function () {
      saveState();
      apply();
    });
  }
  apply();
})();
</script>
</body>
</html>
"@

  Write-AtomicUtf8 $outPath $html
}

$dashPath = Join-Path $orch 'dashboard.html'
$everySec = [math]::Max(1, $Every)
Build-Dashboard $Root $orch $cfg $dashPath
if ($Open) { Open-Dashboard $dashPath }
if (-not $Watch) {
  "Wrote $($dashPath.Replace('\', '/'))"
  return
}
"Watching $($dashPath.Replace('\', '/')) every ${everySec}s (Ctrl+C to stop)"
while ($true) {
  Start-Sleep $everySec
  Build-Dashboard $Root $orch $cfg $dashPath
}
