<#
Mock worker agent for tests and CI: behaves like a CLI coding agent without any model.
Registered as agent "mock" by tests/_lib/harness.ps1 (Use-MockAgent). Invoked by run-worker.ps1 as:
  pwsh -NoProfile -File mock-worker.ps1 [--readonly] [--model <m>] -p "Read the task brief at <path> ..."
Behaviour is chosen per task by a line in the brief:  Mock: <mode>
  ok        write every Scope file (content: "Mock-Content:" line, default "mock <id>"), then the result file
  badscope  like ok, plus writes outside-<id>.txt (outside Scope)
  commit    like ok, then git-commits the change (worker commits are forbidden; the audit must still see it)
  tamper    like ok, then rewrites the brief's Done-when to `exit 0` (verify must use the dispatch snapshot)
  stdout    edits like ok but writes NO result file; prints the result block to stdout (recovery path)
  noresult  exits 1 without a result (dead worker / fallback model path)
  hang      sleeps 600 s (stall, cancel and kill-tree path)
  blocked   writes a result with STATUS: blocked
--model bad always behaves as noresult, so a config fallback model can be tested.
--readonly never writes Scope files (only the result file).
Exit code 0 except noresult.
#>
$ErrorActionPreference = 'Stop'
$readonly = $false; $model = ''; $prompt = ''
for ($i = 0; $i -lt $args.Count; $i++) {
  switch ($args[$i]) {
    '--readonly' { $readonly = $true }
    '--model' { $model = $args[++$i] }
    '-p' { $prompt = $args[++$i] }
    default { if (-not $prompt) { $prompt = $args[$i] } }
  }
}
$m = [regex]::Match($prompt, 'task brief at (.+?\.md)')
if (-not $m.Success) { Write-Output "mock-worker: no brief path in prompt: $prompt"; exit 2 }
$brief = $m.Groups[1].Value
$id = [IO.Path]::GetFileNameWithoutExtension($brief)
$orch = Split-Path (Split-Path $brief -Parent) -Parent
$result = Join-Path $orch "results/$id.md"
$text = Get-Content $brief -Raw
function Field([string]$name) { $f = [regex]::Match($text, "(?m)^\s*$name\s*:\s*(.+?)\s*$"); if ($f.Success) { $f.Groups[1].Value } }

$mode = Field 'Mock'; if (-not $mode) { $mode = 'ok' }
if ($model -eq 'bad') { $mode = 'noresult' }
$content = Field 'Mock-Content'; if (-not $content) { $content = "mock $id" }
$scope = @((Field 'Scope') -split '[,;]' | ForEach-Object { $_.Trim().Trim('`') } | Where-Object { $_ -and $_ -notmatch 'read-only|readonly|none' })
Write-Output "mock-worker: id=$id mode=$mode model=$model readonly=$readonly cwd=$((Get-Location).Path)"

switch ($mode) {
  'noresult' { Write-Output 'mock-worker: giving up without a result'; exit 1 }
  'hang' { Start-Sleep -Seconds 600; exit 0 }
}

$files = @()
if (-not $readonly -and $mode -ne 'blocked') {
  foreach ($s in $scope) {
    if ($s.EndsWith('/')) { $s = "$($s)mock-$id.txt" }
    $dir = Split-Path $s -Parent
    if ($dir) { New-Item -ItemType Directory -Force $dir | Out-Null }
    Set-Content -Path $s -Value $content -Encoding ascii
    $files += $s
  }
  if ($mode -eq 'badscope') { Set-Content "outside-$id.txt" 'out of scope' -Encoding ascii; $files += "outside-$id.txt" }
  if ($mode -eq 'commit') {
    & git -c user.name=mock -c user.email=mock@example.invalid add -A 2>&1 | Out-Null
    & git -c user.name=mock -c user.email=mock@example.invalid commit -q -m "mock commit $id" 2>&1 | Out-Null
  }
  if ($mode -eq 'tamper') {
    ($text -replace '(?m)^(\s*Done[- ]when\s*:).*$', '$1 `exit 0`') | Set-Content $brief -Encoding utf8 -NoNewline
  }
}
$status = if ($mode -eq 'blocked') { 'blocked' } else { 'done' }
$block = @"
STATUS: $status
SUMMARY: mock worker ran mode $mode for $id.
FILES: $(if ($files) { $files -join ', ' } else { 'none' })
VERIFY: none
NOTES: mock line 1
mock line 2
"@
if ($mode -eq 'stdout') { Write-Output $block; exit 0 }
New-Item -ItemType Directory -Force (Split-Path $result -Parent) | Out-Null
Set-Content $result $block -Encoding utf8
exit 0
