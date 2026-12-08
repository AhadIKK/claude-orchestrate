<#
Cross-project worker sessions: one self-contained HTML page with every orchestrate worker (OpenCode, Antigravity,
Claude CLI, ...) in every project, running and past.
  -Open        open the page in the default browser
  -Watch       regenerate every -Every seconds until Ctrl+C; the page then reloads itself at the same pace
  -Add dir     also track this project root (it is remembered); projects register themselves on dispatch
  -Out file    write here instead of ~/.claude/orchestrate/sessions.html
Sources: projects.txt (roots that dispatched; env ORCH_PROJECTS) and history.jsonl (every verification; env
ORCH_HISTORY). Live tasks come from each project's .orch folder; history-only rows are tasks whose .orch files were
archived or deleted. Changes nothing in your projects except the small liveness files status/wait also keep up to date.
#>
param([switch]$Open, [switch]$Watch, [int]$Every = 10, [string[]]$Add = @(), [string]$Out = '')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/lib.ps1"
. "$PSScriptRoot/kind.ps1"
$cfg = Get-OrchConfig
foreach ($a in $Add) { if (Test-Path $a) { Register-OrchProject $a } else { Write-Warning "not found: $a" } }
if (-not $Out) { $Out = Join-Path (Split-Path (Get-ProjectsFile) -Parent) 'sessions.html' }
$outDir = Split-Path $Out -Parent
if ($outDir -and -not (Test-Path $outDir)) { New-Item -ItemType Directory -Force $outDir | Out-Null }

function Esc($v) { if ($null -eq $v) { return '' }; "$v".Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;').Replace("'", '&#39;') }
function Norm([string]$p) { $p.Replace('\', '/').TrimEnd('/').ToLowerInvariant() }
function Fmt-Min($m) { if ($null -eq $m -or $m -lt 0) { return '-' }; if ($m -lt 1) { return '<1m' }; if ($m -lt 60) { return ('{0:N0}m' -f $m) }; '{0:N0}h {1:N0}m' -f [math]::Floor($m / 60), ($m % 60) }
function Fmt-Int([int64]$n) { $n.ToString('N0', [Globalization.CultureInfo]::InvariantCulture) }

function Read-Check([string]$orch, [string]$id) {
  $r = @{ Check = ''; Scope = '' }
  $f = Join-Path $orch "results/$id.check"
  if (Test-Path -LiteralPath $f) {
    foreach ($l in Get-Content -LiteralPath $f -Encoding utf8 -ErrorAction SilentlyContinue) {
      if (-not $r.Check -and $l -match '^CHECK:\s*(.*)') { $r.Check = $Matches[1].Trim() }
      if (-not $r.Scope -and $l -match '^SCOPE:\s*(.*)') { $r.Scope = $Matches[1].Trim() }
    }
  }
  $r
}
function Kind-Of([string]$text) {
  if ($text -match '^(pass|ok)\b') { 'ok' } elseif ($text -match '^(FAIL|OUTSIDE|VIOLATION|outside|fail)') { 'fail' } elseif ($text) { 'muted' } else { 'none' }
}

function Get-Sessions {
  $roots = [ordered]@{}
  $pf = Get-ProjectsFile
  if (Test-Path $pf) { foreach ($r in Get-Content $pf | Where-Object { $_ -and $_.Trim() }) { $roots[(Norm $r)] = $r.Trim() } }
  $hist = @()
  $hp = Get-HistoryPath
  if (Test-Path $hp) {
    $hist = @(Get-Content $hp -Encoding utf8 | Where-Object { $_ -and $_.Trim() } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } })
    foreach ($h in $hist) { if ($h.root -and -not $roots.Contains((Norm $h.root))) { $roots[(Norm $h.root)] = "$($h.root)" } }
  }

  $rows = New-Object System.Collections.ArrayList
  $seen = @{}
  $projects = 0
  foreach ($root in $roots.Values) {
    $orch = Join-Path $root '.orch'
    if (-not (Test-Path (Join-Path $orch 'tasks'))) { continue }
    $projects++
    $name = Split-Path $root -Leaf
    foreach ($t in @(Get-AllTasks $orch $cfg)) {
      if (-not $t.Meta) { continue }   # a brief that was never dispatched is not a session
      $id = "$($t.Id)"
      $seen["$(Norm $root)|$id"] = $true
      $seen["$($name.ToLowerInvariant())|$id"] = $true
      $res = Join-Path $orch "results/$id.md"
      $end = if ($t.State -in 'running', 'stalled', 'queued') { Get-Date }
        elseif (Test-Path -LiteralPath $res) { (Get-Item -LiteralPath $res).LastWriteTime }
        else { Get-LastActivity $orch $t.Meta $cfg }
      $mins = if ($t.Started) { ($end - $t.Started).TotalMinutes } else { $null }
      $tok = $null
      try {
        if ($t.Meta.conv) { $c = Join-Path $orch "logs/$id.tokens.json"; if (Test-Path $c) { $tok = Get-Content $c -Raw | ConvertFrom-Json } }
        else { $tok = Get-LogTokens (Join-Path $orch "logs/$id.log") }
      } catch { }
      $ck = Read-Check $orch $id
      [void]$rows.Add([pscustomobject]@{
          Project = $name; Root = $root; Id = $id; Agent = "$($t.Agent)"; Model = "$($t.Model)"; State = "$($t.State)"
          Started = $t.Started; Minutes = $mins; Idle = $t.IdleMin; Check = $ck.Check; Scope = $ck.Scope
          Tokens = $(if ($tok -and $tok.found) { [int64]$tok.input + [int64]$tok.output } else { $null })
          Cost = $(if ($tok -and $tok.found) { [double]$tok.cost } else { 0 })
          Worktree = [bool]$t.Meta.worktree; ReadOnly = [bool]$t.Meta.readonly; Source = 'live' })
    }
  }
  # history-only: verified tasks whose .orch files are gone (archived by clean.ps1, or the project was removed).
  # Several verifications of one task (retries) collapse to the last one.
  $last = [ordered]@{}
  foreach ($h in $hist) {
    $k = if ($h.root) { "$(Norm $h.root)|$($h.id)" } else { "$("$($h.project)".ToLowerInvariant())|$($h.id)" }
    if ($seen.ContainsKey($k) -or $seen.ContainsKey("$("$($h.project)".ToLowerInvariant())|$($h.id)")) { continue }
    $last[$k] = $h
  }
  foreach ($h in $last.Values) {
    $t = try { [datetime]$h.t } catch { $null }
    $m = if ($null -ne $h.minutes) { [double]$h.minutes } else { $null }
    [void]$rows.Add([pscustomobject]@{
        Project = "$($h.project)"; Root = "$($h.root)"; Id = "$($h.id)"; Agent = "$($h.agent)"; Model = "$($h.model)"; State = 'archived'
        Started = $(if ($t -and $null -ne $m) { $t.AddMinutes(-$m) } else { $t }); Minutes = $m; Idle = 0
        Check = "$($h.check)"; Scope = "$($h.scope)"; Tokens = $null; Cost = 0
        Worktree = $false; ReadOnly = [bool]$h.readonly; Source = 'history' })
  }
  [pscustomobject]@{ Rows = @($rows); Projects = $projects; RootsKnown = $roots.Count }
}

function Build-Page($data) {
  $rows = @($data.Rows)
  $order = @{ running = 0; stalled = 1; queued = 2; dead = 3; failed = 4; blocked = 4; done = 5; cancelled = 6; archived = 7 }
  $rows = @($rows | Sort-Object @{ e = { if ($order.ContainsKey($_.State)) { $order[$_.State] } else { 5 } } }, @{ e = { if ($_.Started) { $_.Started } else { [datetime]::MinValue } }; Descending = $true })
  $count = { param($states) @($rows | Where-Object { $_.State -in $states }).Count }
  $cards = @(
    @('active', 'Running', (& $count @('running', 'stalled'))), @('queued', 'Queued', (& $count @('queued'))),
    @('done', 'Done', (& $count @('done'))), @('failed', 'Failed / blocked', (& $count @('failed', 'blocked'))),
    @('dead', 'Dead', (& $count @('dead'))), @('cancelled', 'Cancelled', (& $count @('cancelled'))),
    @('archived', 'Archived', (& $count @('archived'))), @('all', 'All sessions', $rows.Count))
  $cardHtml = ($cards | ForEach-Object { "<button type=`"button`" class=`"card c-$($_[0])`" data-filter=`"$($_[0])`"><span class=`"lbl`">$($_[1])</span><span class=`"val`">$($_[2])</span></button>" }) -join "`n"

  $sb = New-Object Text.StringBuilder
  foreach ($r in $rows) {
    $grp = switch ($r.State) { { $_ -in 'running', 'stalled' } { 'active' } { $_ -in 'failed', 'blocked' } { 'failed' } default { $r.State } }
    $st = switch ($r.State) { 'running' { 'b-run' } 'stalled' { 'b-warn' } 'done' { 'b-ok' } { $_ -in 'failed', 'blocked', 'dead' } { 'b-fail' } default { 'b-muted' } }
    $flags = @(); if ($r.Worktree) { $flags += 'worktree' }; if ($r.ReadOnly) { $flags += 'read-only' }
    $flagHtml = if ($flags) { ' <span class="tag">' + (Esc ($flags -join ', ')) + '</span>' } else { '' }
    $started = if ($r.Started) { ([datetime]$r.Started).ToString('yyyy-MM-dd HH:mm') } else { '-' }
    $stateText = if ($r.State -eq 'stalled') { "stalled $($r.Idle)m" } else { $r.State }
    $tok = if ($null -ne $r.Tokens) { (Fmt-Int $r.Tokens) + $(if ($r.Cost -gt 0) { ' &middot; $' + ('{0:N3}' -f $r.Cost) } else { '' }) } else { '-' }
    $search = "$($r.Project) $($r.Id) $($r.Agent) $($r.Model) $($r.State)".ToLowerInvariant()
    [void]$sb.AppendLine("<tr data-g=`"$grp`" data-s=`"$(Esc $search)`">" +
      "<td class=`"proj`" title=`"$(Esc $r.Root)`">$(Esc $r.Project)</td><td class=`"mono strong`">$(Esc $r.Id)$flagHtml</td>" +
      "<td>$(Esc $r.Agent)</td><td class=`"mono muted`">$(Esc $(if ($r.Model) { $r.Model } else { '-' }))</td>" +
      "<td><span class=`"badge $st`">$(Esc $stateText)</span></td><td class=`"mono`">$started</td><td class=`"mono num`">$(Fmt-Min $r.Minutes)</td>" +
      "<td><span class=`"pill p-$(Kind-Of $r.Check)`">$(Esc $(if ($r.Check) { $r.Check } else { '-' }))</span></td>" +
      "<td><span class=`"pill p-$(Kind-Of $r.Scope)`">$(Esc $(if ($r.Scope) { $r.Scope } else { '-' }))</span></td><td class=`"mono num`">$tok</td></tr>")
  }
  $body = if ($rows.Count) { $sb.ToString() } else { '<tr><td colspan="10" class="empty">No worker sessions yet. Dispatch a task in any project and it shows up here.</td></tr>' }

  # per-agent summary over everything
  $ag = [ordered]@{}
  foreach ($r in $rows) {
    $k = if ($r.Agent) { $r.Agent } else { '(unknown)' }
    if (-not $ag.Contains($k)) { $ag[$k] = @{ n = 0; pass = 0; checked = 0; min = 0.0; tok = [int64]0; hasTok = $false; active = 0 } }
    $a = $ag[$k]; $a.n++
    if ($r.State -in 'running', 'stalled') { $a.active++ }
    $kc = Kind-Of $r.Check; if ($kc -eq 'ok') { $a.pass++; $a.checked++ } elseif ($kc -eq 'fail') { $a.checked++ }
    if ($r.Minutes -gt 0) { $a.min += $r.Minutes }
    if ($null -ne $r.Tokens) { $a.tok += $r.Tokens; $a.hasTok = $true }
  }
  $agRows = ($ag.Keys | ForEach-Object { $a = $ag[$_]
      $rate = if ($a.checked) { "$($a.pass)/$($a.checked) ($([math]::Round(100.0 * $a.pass / $a.checked))%)" } else { 'n/a' }
      "<tr><td class=`"strong`">$(Esc $_)</td><td class=`"mono num`">$($a.n)</td><td class=`"mono num`">$($a.active)</td><td class=`"mono`">$rate</td><td class=`"mono num`">$(Fmt-Min $a.min)</td><td class=`"mono num`">$(if ($a.hasTok) { Fmt-Int $a.tok } else { 'n/a' })</td></tr>" }) -join "`n"
  if (-not $agRows) { $agRows = '<tr><td colspan="6" class="empty">No sessions yet.</td></tr>' }

  $updated = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
  # only a -Watch run keeps rewriting the file, so only then does reloading show anything new
  $refreshTag = if ($Watch) { "<meta http-equiv=`"refresh`" content=`"$Every`">" } else { '' }
  $liveText = if ($Watch) { "live, reloads every ${Every}s" } else { 'snapshot (run sessions.ps1 -Watch for live updates)' }
  @"
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
$refreshTag
<title>Orchestrate sessions</title>
<style>
:root{--bg:#f6f7f9;--panel:#fff;--text:#1d2330;--muted:#6b7385;--line:#e3e6ec;--run:#2f6fdb;--ok:#1f8a4c;--warn:#b7791f;--fail:#c0392b;--chip:#eef1f5}
@media (prefers-color-scheme: dark){:root{--bg:#111419;--panel:#1a1e26;--text:#e6e9ef;--muted:#8d95a6;--line:#2a303b;--run:#6ea0ff;--ok:#4cc583;--warn:#e0a84a;--fail:#ff6b5e;--chip:#252b35}}
*{box-sizing:border-box}body{margin:0;font:14px/1.45 system-ui,-apple-system,"Segoe UI",sans-serif;background:var(--bg);color:var(--text)}
header{padding:20px 24px 8px;display:flex;flex-wrap:wrap;gap:8px 24px;align-items:baseline}h1{font-size:20px;margin:0}h2{font-size:15px;margin:0 0 10px}
.meta{color:var(--muted);font-size:12px}main{padding:8px 24px 32px;display:grid;gap:16px}
.cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(120px,1fr));gap:10px}
.card{all:unset;cursor:pointer;background:var(--panel);border:1px solid var(--line);border-radius:10px;padding:10px 12px;display:flex;flex-direction:column;gap:2px}
.card:hover{border-color:var(--muted)}.card.on{outline:2px solid var(--run);outline-offset:-1px}
.lbl{font-size:12px;color:var(--muted)}.val{font-size:22px;font-weight:650;font-variant-numeric:tabular-nums}
.c-active .val{color:var(--run)}.c-done .val{color:var(--ok)}.c-failed .val,.c-dead .val{color:var(--fail)}
.panel{background:var(--panel);border:1px solid var(--line);border-radius:10px;padding:14px 16px;overflow-x:auto}
.tools{display:flex;gap:10px;align-items:center;margin-bottom:10px;flex-wrap:wrap}
input[type=search]{font:inherit;padding:6px 10px;border:1px solid var(--line);border-radius:8px;background:var(--bg);color:var(--text);min-width:240px}
table{border-collapse:collapse;width:100%}th,td{text-align:left;padding:7px 10px;border-bottom:1px solid var(--line);vertical-align:top;white-space:nowrap}
th{font-size:12px;color:var(--muted);font-weight:600}tr:last-child td{border-bottom:0}
.mono{font-family:ui-monospace,"Cascadia Code",Consolas,monospace;font-size:12.5px}.num{text-align:right}.muted{color:var(--muted)}.strong{font-weight:600}
.badge,.pill,.tag{display:inline-block;border-radius:999px;padding:1px 8px;font-size:12px;background:var(--chip)}
.b-run{color:#fff;background:var(--run)}.b-ok{color:var(--ok)}.b-warn{color:var(--warn)}.b-fail{color:var(--fail)}.b-muted{color:var(--muted)}
.p-ok{color:var(--ok)}.p-fail{color:var(--fail)}.p-muted,.p-none{color:var(--muted)}.tag{font-size:11px;color:var(--muted);font-weight:400}
.empty{color:var(--muted);text-align:center;padding:20px}.proj{color:var(--muted)}
</style></head><body>
<header><h1>Orchestrate sessions</h1><span class="meta">$($data.Projects) project(s) &middot; updated $updated &middot; $liveText</span></header>
<main>
<section class="cards">
$cardHtml
</section>
<section class="panel"><div class="tools"><h2 style="margin:0">Worker sessions</h2><input type="search" id="q" placeholder="Filter by project, task, agent, model..."><span class="meta" id="shown"></span></div>
<table><thead><tr><th>Project</th><th>Task</th><th>Agent</th><th>Model</th><th>State</th><th>Started</th><th class="num">Duration</th><th>Check</th><th>Scope</th><th class="num">Tokens</th></tr></thead>
<tbody id="rows">
$body
</tbody></table></section>
<section class="panel"><h2>By agent</h2>
<table><thead><tr><th>Agent</th><th class="num">Sessions</th><th class="num">Running</th><th>Check pass rate</th><th class="num">Worker time</th><th class="num">Tokens</th></tr></thead><tbody>
$agRows
</tbody></table></section>
</main>
<script>
(function(){
  var q=document.getElementById('q'),rows=[].slice.call(document.querySelectorAll('#rows tr[data-g]')),cards=[].slice.call(document.querySelectorAll('.card'));
  var f=localStorage.getItem('orchSessF')||'all';q.value=localStorage.getItem('orchSessQ')||'';
  function apply(){var s=q.value.toLowerCase().trim(),n=0;rows.forEach(function(r){var ok=(f==='all'||r.dataset.g===f)&&(!s||r.dataset.s.indexOf(s)>=0);r.style.display=ok?'':'none';if(ok)n++;});
    cards.forEach(function(c){c.classList.toggle('on',c.dataset.filter===f);});document.getElementById('shown').textContent=n+' shown';
    localStorage.setItem('orchSessF',f);localStorage.setItem('orchSessQ',q.value);}
  cards.forEach(function(c){c.addEventListener('click',function(){f=(f===c.dataset.filter)?'all':c.dataset.filter;apply();});});
  q.addEventListener('input',apply);apply();
})();
</script>
</body></html>
"@
}

function Write-Page {
  $html = Build-Page (Get-Sessions)
  $tmp = "$Out.$PID.tmp"
  [IO.File]::WriteAllText($tmp, $html, (New-Object Text.UTF8Encoding $false))
  if (Test-Path -LiteralPath $Out) { [IO.File]::Replace($tmp, $Out, [NullString]::Value) } else { [IO.File]::Move($tmp, $Out) }
}

Write-Page
"SESSIONS $Out"
if ($Open) {
  if ($script:OnWindows) { Start-Process $Out }
  elseif (Get-Variable IsMacOS -ValueOnly -ErrorAction SilentlyContinue) { & open $Out }
  else { & xdg-open $Out }
}
if ($Watch) { while ($true) { Start-Sleep -Seconds $Every; try { Write-Page } catch { Write-Warning $_ } } }
