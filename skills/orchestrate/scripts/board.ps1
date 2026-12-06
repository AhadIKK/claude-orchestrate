<#
Regenerate the task table in .orch/board.md between the markers <!-- tasks:begin --> and <!-- tasks:end -->.
  -Root dir   project root (default: current directory)
One row per task: id | agent | model | scope | state | check | worktree. The check cell is the first word
after CHECK: in .orch/results/<id>.check (or "-" when there is none). Markers are appended when missing;
text outside them is never touched, so hand-written notes above the region survive.
Writes a temp file and swaps it in, like Save-Meta, so two concurrent runs never leave a half-written board.
#>
param([string]$Root = (Get-Location).Path)
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$Root = (Resolve-Path $Root).Path
$orch = Join-Path $Root '.orch'
if (-not (Test-Path $orch)) { New-Item -ItemType Directory -Force $orch | Out-Null }

function Format-Cell($v) {
  $s = if ($null -eq $v) { '' } else { "$v" }
  $s = ($s -replace '\r?\n', ' ').Trim()
  if (-not $s) { '-' } else { $s.Replace('|', '\|') }
}

function Get-CheckWord([string]$orch, [string]$id) {
  $f = Join-Path $orch "results/$id.check"
  if (-not (Test-Path $f)) { return '-' }
  $line = @(Get-Content $f -ErrorAction SilentlyContinue | Where-Object { $_ -match '^CHECK:' } | Select-Object -First 1)
  if (-not $line.Count) { return '-' }
  $rest = ($line[0] -replace '^CHECK:\s*', '').Trim()
  $word = ($rest -split '\s+')[0]
  if (-not $word) { '-' } else { $word.Trim('`', '"', "'") }
}

$rows = New-Object System.Collections.ArrayList
foreach ($t in @(Get-AllTasks $orch $cfg)) {
  $id = "$($t.Id)"
  $scope = @(Get-TaskScope $orch $id $t.Meta | Where-Object { $_ })
  $scopeText = if ($scope.Count) { $scope -join ', ' } else { '-' }
  $worktree = if ($t.Meta -and $t.Meta.worktree) { 'yes' } else { 'no' }
  [void]$rows.Add("| $(Format-Cell $id) | $(Format-Cell $t.Agent) | $(Format-Cell $t.Model) | $(Format-Cell $scopeText) | $(Format-Cell $t.State) | $(Format-Cell (Get-CheckWord $orch $id)) | $worktree |")
}

$table = @(
  '| id | agent | model | scope | state | check | worktree |',
  '| --- | --- | --- | --- | --- | --- | --- |'
) + @($rows)
$body = $table -join "`n"

$begin = '<!-- tasks:begin -->'
$end = '<!-- tasks:end -->'
$bp = Join-Path $orch 'board.md'
$text = if (Test-Path $bp) { [IO.File]::ReadAllText($bp) } else { '' }
if ($null -eq $text) { $text = '' }

# Replace only the region between the markers; when there is no end marker, close the region at EOF.
$bi = $text.IndexOf($begin)
$ei = if ($bi -ge 0) { $text.IndexOf($end, $bi + $begin.Length) } else { -1 }
if ($bi -ge 0 -and $ei -ge 0) {
  $new = $text.Substring(0, $bi + $begin.Length) + "`n" + $body + "`n" + $text.Substring($ei)
} elseif ($bi -ge 0) {
  $new = $text.Substring(0, $bi + $begin.Length) + "`n" + $body + "`n" + $end + "`n"
} else {
  $sep = if ($text.Length -and -not $text.EndsWith("`n")) { "`n" } else { '' }
  $new = $text + $sep + $begin + "`n" + $body + "`n" + $end + "`n"
}

# atomic: write a temp file, then swap it in, so a concurrent reader never sees a half-written board
$tmp = "$bp.$PID.tmp"
[IO.File]::WriteAllText($tmp, $new, (New-Object System.Text.UTF8Encoding($false)))
for ($i = 0; $i -lt 20; $i++) {
  try { if (Test-Path $bp) { [IO.File]::Replace($tmp, $bp, [NullString]::Value) } else { [IO.File]::Move($tmp, $bp) }; return }
  catch { Start-Sleep -Milliseconds 50 }
}
Move-Item $tmp $bp -Force
