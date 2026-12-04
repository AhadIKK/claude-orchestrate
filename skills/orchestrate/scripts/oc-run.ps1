# Runs one OpenCode task; if the primary model ends without writing a result, retries once on the fallback model.
param([string]$Exe, [string]$Model, [string]$Fallback, [string]$Id, [string]$Prompt, [string]$Result, [string]$Log)
& $Exe run --auto -m $Model --title "orch-$Id" $Prompt *>> $Log
if (-not (Test-Path $Result) -and $Fallback -and $Fallback -ne $Model) {
  "`n=== primary $Model produced no result (exit $LASTEXITCODE); retrying on $Fallback ===" | Add-Content $Log
  & $Exe run --auto -m $Fallback --title "orch-$Id-fb" $Prompt *>> $Log
}
