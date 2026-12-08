# Regression test: wait.ps1 Show-Result must print the whole NOTES block (not just the NOTES: line),
# cap it at 20 note lines, truncate each line to 300 chars, and point at the result file when cut.
# Runs on Windows PowerShell 5.1 and pwsh 7.
# never write into the real history or project registry, even when run on its own
if (-not $env:ORCH_HISTORY) { $env:ORCH_HISTORY = Join-Path ([IO.Path]::GetTempPath()) ('orch-history-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.jsonl') }
if (-not $env:ORCH_PROJECTS) { $env:ORCH_PROJECTS = Join-Path ([IO.Path]::GetTempPath()) ('orch-projects-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt') }
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$wait = Join-Path $repo 'skills/orchestrate/scripts/wait.ps1'
$failures = New-Object System.Collections.ArrayList

function Assert-Contains([string]$haystack, [string]$needle, [string]$what) {
  if (-not $haystack.Contains($needle)) {
    Write-Host "FAIL: $what (missing: $needle)" -ForegroundColor Red
    [void]$failures.Add($what)
  }
}
function Assert-NotContains([string]$haystack, [string]$needle, [string]$what) {
  if ($haystack.Contains($needle)) {
    Write-Host "FAIL: $what (unexpected: $needle)" -ForegroundColor Red
    [void]$failures.Add($what)
  }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('orch-wait-notes-' + [guid]::NewGuid().ToString('N'))
try {
  $orch = Join-Path $tmp '.orch'
  foreach ($d in 'tasks', 'results', 'logs') { New-Item -ItemType Directory -Force (Join-Path $orch $d) | Out-Null }
  if (Get-Command git -ErrorAction SilentlyContinue) { & git -C $tmp init -q 2>$null }

  Set-Content (Join-Path $orch 'tasks/x.md') '# x' -Encoding utf8
  Set-Content (Join-Path $orch 'results/x.check') 'CHECK: ok' -Encoding utf8
  $meta = @{ id = 'x'; agent = 'test'; model = 'test-model'; started = (Get-Date).ToString('o') } | ConvertTo-Json
  Set-Content (Join-Path $orch 'logs/x.meta.json') $meta -Encoding utf8

  # Case 1: plain three-line NOTES block.
  Set-Content (Join-Path $orch 'results/x.md') @(
    'STATUS: done',
    'SUMMARY: multi-line notes test',
    'FILES: none',
    'NOTES: first finding',
    'second finding',
    'third finding'
  ) -Encoding utf8
  $out = (& $wait -Ids x -Timeout 0 -Root $tmp 2>&1 | Out-String)
  Assert-Contains $out 'SUMMARY: multi-line notes test' 'SUMMARY line is printed'
  Assert-Contains $out 'NOTES: first finding' 'NOTES header line is printed'
  Assert-Contains $out 'second finding' 'first NOTES continuation line is printed'
  Assert-Contains $out 'third finding' 'second NOTES continuation line is printed'

  # Case 2: 25 note continuation lines -> 20 shown, long line truncated to 300 chars, truncation marker.
  $r2 = @('STATUS: done', 'SUMMARY: long notes', 'FILES: none', 'NOTES: head', ('A' * 400))
  for ($i = 2; $i -le 25; $i++) { $r2 += ('note-line-{0:D2}' -f $i) }
  Set-Content (Join-Path $orch 'results/x.md') $r2 -Encoding utf8
  $out = (& $wait -Ids x -Timeout 0 -Root $tmp 2>&1 | Out-String)
  Assert-Contains $out 'note-line-20' '20th note line is printed'
  Assert-NotContains $out 'note-line-21' 'note lines past the 20-line cap are hidden'
  Assert-Contains $out ('A' * 300) 'long note line keeps its first 300 chars'
  Assert-NotContains $out ('A' * 301) 'long note line is truncated at 300 chars'
  Assert-Contains $out '... (5 more lines in .orch/results/x.md)' 'truncation marker names the result file'

  # Case 3: a blank line followed by another result field ends the NOTES block.
  Set-Content (Join-Path $orch 'results/x.md') @(
    'STATUS: done',
    'SUMMARY: stop at next field',
    'FILES: none',
    'NOTES: keep me',
    '',
    'STATUS: stray field',
    'hidden-line'
  ) -Encoding utf8
  $out = (& $wait -Ids x -Timeout 0 -Root $tmp 2>&1 | Out-String)
  Assert-Contains $out 'NOTES: keep me' 'NOTES line before a following field is printed'
  Assert-NotContains $out 'hidden-line' 'lines after a following result field are not printed'

  # Case 4: "NOTES: none" stays hidden.
  Set-Content (Join-Path $orch 'results/x.md') @(
    'STATUS: done',
    'SUMMARY: nothing to note',
    'FILES: none',
    'NOTES: none'
  ) -Encoding utf8
  $out = (& $wait -Ids x -Timeout 0 -Root $tmp 2>&1 | Out-String)
  Assert-NotContains $out 'NOTES: none' 'empty NOTES stays hidden'
} finally {
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures.Count) {
  Write-Host "$($failures.Count) assertion(s) failed." -ForegroundColor Red
  exit 1
}
Write-Host 'PASS: wait.ps1 prints full NOTES blocks with truncation.'
exit 0
