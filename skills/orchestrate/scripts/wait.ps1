<#
Wait for task results; prints only the compact result header of each.
  -Ids a,b,c     task ids (default: every brief without a result yet)
  -Timeout <s>   seconds to wait (0 = just report status now). Default 900.
  -Any           return as soon as ONE task finishes (lets the advisor react early)
  -Root <dir>
#>
param([string[]]$Ids, [int]$Timeout = 900, [switch]$Any, [string]$Root = (Get-Location).Path)
$orch = Join-Path (Resolve-Path $Root).Path '.orch'
if (-not $Ids) {
  $Ids = Get-ChildItem "$orch\tasks" -Filter *.md | ForEach-Object { $_.BaseName } |
         Where-Object { -not (Test-Path "$orch\results\$_.md") }
}
$Ids = $Ids | ForEach-Object { $_ -split ',' } | Where-Object { $_ }
$deadline = (Get-Date).AddSeconds($Timeout)
$reported = @{}
do {
  foreach ($id in $Ids) {
    if ($reported[$id]) { continue }
    $res = "$orch\results\$id.md"
    if (Test-Path $res) {
      Start-Sleep -Milliseconds 500
      "== $id"; (Get-Content $res -TotalCount 12) -join "`n"; $reported[$id] = 1; continue
    }
    $pidf = "$orch\logs\$id.pid"   # OpenCode: detect a worker that exited without a result
    if ((Test-Path $pidf) -and -not (Get-Process -Id (Get-Content $pidf) -ErrorAction SilentlyContinue)) {
      "== $id`nSTATUS: failed (worker exited without result). Log tail:"
      Get-Content "$orch\logs\$id.log" -Tail 8 -ErrorAction SilentlyContinue | ForEach-Object { $_ -replace '\x1b\[[0-9;]*m','' }
      $reported[$id] = 1
    }
  }
  $left = @($Ids | Where-Object { -not $reported[$_] })
  if ($left.Count -eq 0 -or ($Any -and $reported.Count -gt 0) -or (Get-Date) -ge $deadline) { break }
  Start-Sleep 5
} while ($true)
if ($left.Count) { "PENDING: $($left -join ', ')" }
$msgs = "$orch\messages.md"
if (Test-Path $msgs) { $t = Get-Content $msgs -Tail 5 | Where-Object { $_ -match '^\[' }; if ($t) { "-- recent messages:"; $t } }
