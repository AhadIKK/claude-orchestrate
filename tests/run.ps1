<#
Runs every tests/test-*.ps1 in a child process of the current shell (pwsh or Windows PowerShell 5.1).
  -Filter flow     run only tests whose name contains "flow"
  -Verbose         show each test's full output (otherwise only on failure)
Exit code 1 if any test fails. No real agents are needed: tests use tests/_lib/mock-worker.ps1.
#>
param([string]$Filter = '', [switch]$ShowOutput)
$shell = (Get-Process -Id $PID).Path
$tests = Get-ChildItem (Join-Path $PSScriptRoot 'test-*.ps1') | Where-Object { $_.Name -like "*$Filter*" } | Sort-Object Name
"Running $($tests.Count) test file(s) with PowerShell $($PSVersionTable.PSVersion) on $([Environment]::OSVersion.Platform)"
$failed = @()
foreach ($t in $tests) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $out = & $shell -NoProfile -ExecutionPolicy Bypass -File $t.FullName 2>&1 | ForEach-Object { "$_" }
  $code = $LASTEXITCODE; $sw.Stop()
  $mark = if ($code -eq 0) { 'PASS' } else { 'FAIL'; $failed += $t.Name }
  '{0}  {1,-28} {2,6:N1}s' -f $mark, $t.Name, $sw.Elapsed.TotalSeconds
  if ($code -ne 0 -or $ShowOutput) { $out | ForEach-Object { "      $_" } }
}
if ($failed.Count) { "`n$($failed.Count) failed: $($failed -join ', ')"; exit 1 }
"`nAll $($tests.Count) passed."
exit 0
