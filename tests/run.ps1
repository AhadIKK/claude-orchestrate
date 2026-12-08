<#
Runs every tests/test-*.ps1 in a child process of the current shell (pwsh or Windows PowerShell 5.1).
  -Filter flow       run only tests whose name contains "flow"
  -ShowOutput        show each test's full output (otherwise only on failure)
  -TimeoutSec 300    a test still running after this is killed (with its whole process tree) and counted as FAIL,
                     so a hang can never stall the run or CI
Exit code 1 if any test fails. No real agents are needed: tests use tests/_lib/mock-worker.ps1.
#>
param([string]$Filter = '', [switch]$ShowOutput, [int]$TimeoutSec = 300)
$shell = (Get-Process -Id $PID).Path
$onWindows = ($env:OS -eq 'Windows_NT')
$tests = Get-ChildItem (Join-Path $PSScriptRoot 'test-*.ps1') | Where-Object { $_.Name -like "*$Filter*" } | Sort-Object Name
"Running $($tests.Count) test file(s) with PowerShell $($PSVersionTable.PSVersion) on $([Environment]::OSVersion.Platform)"
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('orch-run-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $tmp | Out-Null

# Kill a process and everything it started (dispatched workers included).
function Stop-Tree([int]$procId) {
  if ($onWindows) { taskkill /PID $procId /T /F 2>&1 | Out-Null; return }
  $kids = @(& pgrep -P $procId 2>$null)
  foreach ($k in $kids) { if ($k) { Stop-Tree ([int]$k) } }
  Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue
}

# tests must never touch the real routing history; children inherit this
$env:ORCH_HISTORY = Join-Path $tmp 'history.jsonl'
$env:ORCH_PROJECTS = Join-Path $tmp 'projects.txt'
$failed = @()
foreach ($t in $tests) {
  $out = Join-Path $tmp "$($t.BaseName).out"
  $sw = [Diagnostics.Stopwatch]::StartNew()
  # stdout/stderr go to files, so a leftover background process can't hold this runner's output open
  $sp = @{ FilePath = $shell; ArgumentList = "-NoProfile -ExecutionPolicy Bypass -File `"$($t.FullName)`""; PassThru = $true
    RedirectStandardOutput = $out; RedirectStandardError = "$out.err" }
  if ($onWindows) { $sp.WindowStyle = 'Hidden' }
  $p = Start-Process @sp
  $null = $p.Handle   # keep the handle so ExitCode survives (.NET quirk)
  $timedOut = -not $p.WaitForExit($TimeoutSec * 1000)
  if ($timedOut) { Stop-Tree $p.Id; $null = $p.WaitForExit(10000) }
  $sw.Stop()
  $code = if ($timedOut) { -1 } else { $p.ExitCode }
  $lines = @(Get-Content $out, "$out.err" -ErrorAction SilentlyContinue)
  $mark = if ($code -eq 0) { 'PASS' } else { 'FAIL'; $failed += $t.Name }
  '{0}  {1,-28} {2,6:N1}s{3}' -f $mark, $t.Name, $sw.Elapsed.TotalSeconds, $(if ($timedOut) { "  (timed out after ${TimeoutSec}s, killed)" } else { '' })
  if ($code -ne 0 -or $ShowOutput) { $lines | ForEach-Object { "      $_" } }
}
Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
if ($failed.Count) { "`n$($failed.Count) failed: $($failed -join ', ')"; exit 1 }
"`nAll $($tests.Count) passed."
exit 0
