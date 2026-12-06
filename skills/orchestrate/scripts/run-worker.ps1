# Runs one CLI worker job (written by dispatch.ps1). Tries each model in order until a result file appears.
param([Parameter(Mandatory)][string]$Job)
. "$PSScriptRoot/lib.ps1"
$j = Get-Content $Job -Raw | ConvertFrom-Json
# Windows PowerShell 5.1 writes *>> redirection as UTF-16 unless told otherwise; keep the log UTF-8 like the
# lines Add-Content appends (redirection honours this default since 5.1; pwsh 7 is UTF-8 already).
$PSDefaultParameterValues['Out-File:Encoding'] = 'utf8'

# If the worker could not write its result file (e.g. a read-only agent), recover the result block from its output.
function Save-ResultFromLog {
  if (-not (Test-Path $j.log)) { return }
  $text = (Get-Content $j.log | ForEach-Object {
    if ($_ -match '^\s*\{') { try { $o = $_ | ConvertFrom-Json; if ($o.type -eq 'text') { $o.part.text } } catch {} } else { $_ }
  }) -join "`n"
  $text = $text -replace '\x1b\[[0-9;]*[A-Za-z]', ''
  $i = $text.LastIndexOf('STATUS:')
  if ($i -lt 0) { return }
  $block = ($text.Substring($i) -split "`n" | Where-Object { $_ -notmatch '^\s*```' }) -join "`n"
  $end = [regex]::Match($block, '(?ms)^NOTES:.*?(?=\n\s*\n|\z)')
  if ($end.Success) { $block = $block.Substring(0, $end.Index + $end.Length) }
  if ($block -match '(?m)^SUMMARY:') {
    Set-Content $j.result ($block.Trim() + "`n") -Encoding utf8
    "`n=== result recovered from worker output ===" | Add-Content $j.log -Encoding utf8
  }
}

$i = 0
foreach ($model in @($j.models)) {
  $a = @($j.args)
  if ($model -and $j.model_flag) { $a += $j.model_flag; $a += $model }
  if ($j.prompt_flag) { $a += $j.prompt_flag }
  $a += $j.prompt
  if ($i -gt 0) { "`n=== no result from previous model; retrying on $model ===" | Add-Content $j.log -Encoding utf8 }
  & $j.exe @a *>> $j.log
  $code = $LASTEXITCODE
  if (-not (Test-Path $j.result)) { Save-ResultFromLog }
  Write-Event $j.orch @{ ev = 'worker_exit'; id = $j.id; model = $model; exit = $code; result = (Test-Path $j.result) }
  if (Test-Path $j.result) { break }
  $i++
}
