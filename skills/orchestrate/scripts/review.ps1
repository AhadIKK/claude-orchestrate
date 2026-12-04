<#
Review panel: send the same read-only review of a diff to several workers at once; the advisor then merges
their findings (read the NOTES of each result instead of the diff itself).
  -Range   git range to review, e.g. HEAD~1..HEAD or main...feature (default: uncommitted changes vs HEAD)
  -Agents  workers to ask (default: agy,oc)
  -Focus   optional extra instruction, e.g. "security" or "error handling"
Prints the review task ids; collect with wait.ps1 -Ids <ids>.
#>
param([string]$Range = '', [string[]]$Agents = @('agy', 'oc'), [string]$Focus = '', [string]$Root = (Get-Location).Path, [string]$Model = '')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/lib.ps1"
$Root = (Resolve-Path $Root).Path
if (-not (Test-GitRepo $Root)) { throw 'review.ps1 needs a git repository.' }
$orch = Join-Path $Root '.orch'; Initialize-Orch $orch
$diffCmd = if ($Range) { "git diff $Range" } else { 'git diff HEAD' }
$stat = (git -C $Root diff --stat @($(if ($Range) { $Range } else { 'HEAD' })) | Select-Object -Last 1)
if ($LASTEXITCODE -ne 0) { throw "git could not diff '$Range': $(($script:GitErr | Where-Object { $_ -match 'fatal' } | Select-Object -First 1))" }
if (-not $stat) { throw "Nothing to review: '$diffCmd' is empty." }
$stamp = Get-Date -Format 'MMdd-HHmm'
$ids = @()
foreach ($a in ($Agents | ForEach-Object { $_ -split ',' } | Where-Object { $_ })) {
  $id = "review-$stamp-$a"
  @"
# ${id}: code review
Goal: Review the changes shown by ``$diffCmd`` (run it in the work directory; $stat). Read surrounding code only where needed.
Look for: bugs, wrong logic, unhandled errors and edge cases, security problems, broken interfaces, missing tests.$(if ($Focus) { " Focus especially on: $Focus." })
Report only real defects, most severe first, max 10. No style nits, no praise. If there are none, say so.
Scope: read-only
Done-when: result written with findings under NOTES.
"@ | Set-Content (Join-Path $orch "tasks/$id.md") -Encoding utf8
  & "$PSScriptRoot/dispatch.ps1" -Agent $a -Id $id -Root $Root -ReadOnly -Model $Model
  $ids += $id
}
"REVIEW IDS: $($ids -join ',')"
