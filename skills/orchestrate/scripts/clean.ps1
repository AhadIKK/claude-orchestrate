<#
Archive finished tasks out of .orch so status/wait stay short.
  -Days    only archive tasks whose result/meta is at least this many days old (default 0 = every finished task)
  -WhatIf  print what would happen; move nothing
Finished = done | blocked | failed | cancelled | dead. Moves tasks/<id>.md, results/<id>.*, logs/<id>.* and tmp/<id>/
into .orch/archive/<yyyy-MMdd-HHmm>/. Never touches running or stalled tasks, worktree tasks whose worktree still
exists (integrate or discard them first), HANDOFF.md, board.md, messages.md, events.jsonl or ports.lock itself.
The archived ids are dropped from the port registry in logs/ports.lock only if the lock can be taken right away.
#>
param([string]$Root = (Get-Location).Path, [int]$Days = 0, [switch]$WhatIf)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$Root = (Resolve-Path $Root).Path
$orch = Join-Path $Root '.orch'
if (-not (Test-Path (Join-Path $orch 'tasks'))) { 'Nothing to clean: no .orch/tasks folder.'; return }

$stamp = (Get-Date).ToString('yyyy-MMdd-HHmm')
$archive = Join-Path $orch "archive/$stamp"
for ($n = 2; (Test-Path $archive); $n++) { $archive = Join-Path $orch "archive/$stamp-$n" }   # a second run in the same minute
$cutoff = (Get-Date).AddDays(-$Days)
$finishedStates = 'done', 'blocked', 'failed', 'cancelled', 'dead'

# Files that belong to one task: exactly "<id>.<anything>" (so id "a" never takes "ab.md").
function Get-TaskFiles([string]$dir, [string]$id) {
  if (-not (Test-Path $dir)) { return @() }
  @(Get-ChildItem $dir -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name.StartsWith("$id.", [StringComparison]::OrdinalIgnoreCase) -and $_.Name -ne 'ports.lock' })
}

$archived = New-Object System.Collections.Generic.List[string]
$kept = 0
foreach ($t in @(Get-AllTasks $orch $cfg)) {
  $id = $t.Id; $meta = $t.Meta
  if ($t.State -notin $finishedStates) { "keep ${id}: $($t.State)"; $kept++; continue }
  if ($meta -and $meta.worktree -and $meta.workdir -and (Test-Path $meta.workdir)) { "keep ${id}: worktree not integrated"; $kept++; continue }
  if ($meta -and $meta.pid -and (Test-ProcessAlive $meta.pid $meta)) { "keep ${id}: worker process $($meta.pid) still alive"; $kept++; continue }
  $times = @()
  foreach ($f in (Join-Path $orch "results/$id.md"), (Join-Path $orch "logs/$id.meta.json")) { if (Test-Path $f) { $times += (Get-Item $f).LastWriteTime } }
  $newest = if ($times.Count) { ($times | Measure-Object -Maximum).Maximum } else { (Get-Item (Join-Path $orch "tasks/$id.md")).LastWriteTime }
  if ($newest -gt $cutoff) { "keep ${id}: $($t.State), newer than $Days day(s)"; $kept++; continue }

  $moves = @()
  $brief = Join-Path $orch "tasks/$id.md"
  if (Test-Path $brief) { $moves += , @($brief, 'tasks') }
  foreach ($sub in 'results', 'logs') { foreach ($f in (Get-TaskFiles (Join-Path $orch $sub) $id)) { $moves += , @($f.FullName, $sub) } }
  $tmp = Join-Path $orch "tmp/$id"
  if (Test-Path $tmp -PathType Container) { $moves += , @($tmp, 'tmp') }

  if ($WhatIf) { "would archive ${id} ($($t.State), $($moves.Count) item(s))"; $archived.Add($id); continue }
  $failed = @()
  foreach ($m in $moves) {
    $dest = Join-Path $archive $m[1]
    try {
      New-Item -ItemType Directory -Force $dest | Out-Null
      Move-Item -LiteralPath $m[0] -Destination $dest -Force -ErrorAction Stop
    } catch { $failed += "$(Split-Path $m[0] -Leaf) ($($_.Exception.Message))" }
  }
  if ($failed.Count) { "partial ${id}: could not move $($failed -join '; ')" } else { "archived ${id} ($($t.State))" }
  $archived.Add($id)
}

# Drop archived ids from the port registry, but only if nobody holds the lock (a dispatch may be running).
$regNote = ''
$lockPath = Join-Path $orch 'logs/ports.lock'
if (-not $WhatIf -and $archived.Count -and (Test-Path $lockPath)) {
  $lock = $null
  try { $lock = [IO.File]::Open($lockPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) } catch { $regNote = '; port registry busy, left as is' }
  if ($lock) {
    try {
      $raw = (New-Object IO.StreamReader($lock, [Text.Encoding]::UTF8, $true, 4096, $true)).ReadToEnd()
      $reg = [ordered]@{}
      if ($raw.Trim()) { try { ($raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $reg[$_.Name] = [int]$_.Value } } catch { $reg = $null; $regNote = '; port registry unreadable, left as is' } }
      if ($reg) {
        $removed = 0
        foreach ($id in $archived) { if ($reg.Contains($id)) { $reg.Remove($id); $removed++ } }
        if ($removed) {
          $json = if ($reg.Count) { $reg | ConvertTo-Json -Compress } else { '{}' }
          $bytes = [Text.Encoding]::UTF8.GetBytes($json)
          $lock.SetLength(0); $lock.Position = 0; $lock.Write($bytes, 0, $bytes.Length); $lock.Flush()
          $regNote = "; $removed port block(s) released"
        }
      }
    } finally { $lock.Dispose() }
  }
}

if ($WhatIf) { "TOTAL: would archive $($archived.Count), keep $kept (WhatIf: nothing moved)" }
elseif ($archived.Count) { "TOTAL: archived $($archived.Count), kept $kept -> $($archive.Replace('\', '/'))$regNote" }
else { "TOTAL: archived 0, kept $kept" }
