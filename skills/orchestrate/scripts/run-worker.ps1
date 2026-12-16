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

# ---------------- optional container sandbox ----------------
# config "sandbox": { mode: off|docker|podman|on, engine, engine_args, image, network, mounts, env }; env ORCH_SANDBOX overrides mode.
# The worker's cwd (set by dispatch) is the work directory; it is mounted at /work and the .orch folder at /orch.
$cfg = Get-OrchConfig
$sb = $cfg.sandbox
$mode = if ($sb -and $sb.mode) { [string]$sb.mode } else { 'off' }
if ($env:ORCH_SANDBOX) { $mode = $env:ORCH_SANDBOX }
$mode = $mode.Trim().ToLower()
$sandboxed = $mode -and $mode -notin 'off', 'false', 'no', '0', 'none'
$prompt = $j.prompt
$exe = $j.exe
$pre = @()   # engine run ... image   (prepended to the agent command)
$maps = @()  # host path -> container path
function ConvertTo-ContainerPath([string]$s) {
  if (-not $s) { return $s }
  foreach ($m in $script:maps) {
    $h = $m.From.TrimEnd('\', '/')
    foreach ($form in @($h.Replace('/', '\'), $h.Replace('\', '/')) | Select-Object -Unique) {
      $s = [regex]::Replace($s, [regex]::Escape($form) + '(?=$|[\\/"''\s`),;:.])', $m.To, 'IgnoreCase')
    }
  }
  $s
}
if ($sandboxed) {
  $engine = if ($sb -and $sb.engine) { [string]$sb.engine } else { 'docker' }
  if ($mode -in 'docker', 'podman' -and $engine -in 'docker', 'podman') { $engine = $mode }
  $engineExe = Find-Exe @($engine)
  $fail = $null
  if (-not $engineExe) { $fail = "sandbox engine '$engine' not found (install it, set sandbox.engine, or ORCH_SANDBOX=off)" }
  elseif (-not ($sb -and $sb.image)) { $fail = "sandbox image not set (set sandbox.image in ~/.claude/orchestrate.config.json, or ORCH_SANDBOX=off)" }
  if ($fail) {
    "=== $fail ===" | Add-Content $j.log -Encoding utf8
    Write-Event $j.orch @{ ev = 'worker_exit'; id = $j.id; model = ''; exit = 127; result = $false; error = $fail }
    exit 1
  }
  $workdir = (Get-Location).Path
  $orchHost = (Resolve-Path $j.orch).Path
  # Host path -> container path, longest (most specific) first: .orch usually lives inside the work directory.
  $script:maps = @(@(@{ From = $orchHost; To = '/orch' }, @{ From = $workdir; To = '/work' }) | Sort-Object { $_.From.Length } -Descending)
  # The brief and contract carry host paths: hand the agent a copy rewritten to container paths.
  $brief = Join-Path $orchHost "tasks/$($j.id).md"
  $sbBrief = Join-Path $orchHost "tasks/$($j.id).sandbox.md"
  if (Test-Path $brief) {
    $text = ConvertTo-ContainerPath (Get-Content $brief -Raw)
    [IO.File]::WriteAllText($sbBrief, $text, (New-Object Text.UTF8Encoding $false))
  }
  $prompt = ConvertTo-ContainerPath ($j.prompt -replace "tasks/$([regex]::Escape($j.id))\.md", "tasks/$($j.id).sandbox.md")

  $net = if ($sb.PSObject.Properties['network']) { [string]$sb.network } else { 'default' }
  $pre = @($sb.engine_args | Where-Object { $_ -ne $null } | ForEach-Object { [string]$_ })
  $pre += 'run', '--rm', '-i'
  if ($net) { $pre += '--network', $net }
  $pre += '-v', "$($workdir.Replace('\', '/')):/work", '-v', "$($orchHost.Replace('\', '/')):/orch", '-w', '/work'
  foreach ($mnt in @($sb.mounts | Where-Object { $_ })) { $pre += '-v', (X ([string]$mnt)) }
  # -e NAME (no value) makes the engine copy the value from this process's environment: it never appears in argv or the log.
  foreach ($n in @($sb.env | Where-Object { $_ })) { $pre += '-e', ([string]$n -replace '=.*$', '') }
  if ($env:ORCH_TASK_ID) { $pre += '-e', 'ORCH_TASK_ID' }
  if ($env:ORCH_PORT_BASE) { $pre += '-e', 'ORCH_PORT_BASE' }
  $pre += '-e', "ORCH_TMP=/orch/tmp/$($j.id)"
  $pre += [string]$sb.image
  # inside the image the agent is on PATH: use the bare command name, not the host install path
  $exe = [IO.Path]::GetFileNameWithoutExtension(($j.exe -replace '\\', '/').Split('/')[-1])
  $shown = ($pre | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
  "=== sandbox: $engine $shown $exe ... ===" | Add-Content $j.log -Encoding utf8
}

# Each attempt's log text is classified (Get-AttemptOutcome):
#   quota -> remember the limit (limits.json) and skip every later model on the same allowance (all Go models share one)
#   stop  -> the model ended cleanly without a result: another model would only spend more; write a blocked result
#   error/other -> next model
# Models whose allowance is known to be used up are skipped before they start.
function Save-BlockedResult([string]$summary, [string]$notes) {
  if (Test-Path $j.result) { return }
  Set-Content $j.result "STATUS: blocked`nSUMMARY: $summary`nFILES: none`nNOTES: $notes`n" -Encoding utf8
  "`n=== $summary ===" | Add-Content $j.log -Encoding utf8
}
$i = 0; $lastQuota = $null
foreach ($model in @($j.models)) {
  $until = Get-ModelLimit $model
  if ($until) {
    "`n=== skipping $model`: its usage limit resets at $($until.ToString('HH:mm')) ===" | Add-Content $j.log -Encoding utf8
    Write-Event $j.orch @{ ev = 'model_skipped'; id = $j.id; model = $model; until = $until.ToString('o') }
    $i++; continue
  }
  $a = @(@($j.args) | ForEach-Object { if ($sandboxed) { ConvertTo-ContainerPath ([string]$_) } else { $_ } })
  if ($model -and $j.model_flag) { $a += $j.model_flag; $a += $model }
  if ($j.prompt_flag) { $a += $j.prompt_flag }
  $a += $prompt
  if ($i -gt 0) { "`n=== no result from previous model; retrying on $model ===" | Add-Content $j.log -Encoding utf8 }
  $start = if (Test-Path $j.log) { (Get-Item $j.log).Length } else { 0 }
  if ($sandboxed) { & $engineExe @pre $exe @a *>> $j.log }
  else { & $exe @a *>> $j.log }
  $code = $LASTEXITCODE
  if ($sandboxed -and -not (Test-Path $j.result)) {
    # an agent that names its result after the brief file it was given writes <id>.sandbox.md: adopt it
    $alt = Join-Path (Split-Path $j.result -Parent) "$($j.id).sandbox.md"
    if (Test-Path $alt) { Move-Item $alt $j.result -Force }
  }
  if (-not (Test-Path $j.result)) { Save-ResultFromLog }
  Write-Event $j.orch @{ ev = 'worker_exit'; id = $j.id; model = $model; exit = $code; result = (Test-Path $j.result) }
  if (Test-Path $j.result) { break }
  $seg = ''
  try { $fs = [IO.File]::Open($j.log, 'Open', 'Read', 'ReadWrite'); [void]$fs.Seek($start, 'Begin'); $seg = (New-Object IO.StreamReader($fs)).ReadToEnd(); $fs.Close() } catch { }
  $o = Get-AttemptOutcome ($seg -replace "`0", '')
  if ($o.Kind -eq 'quota') {
    $key = if ($o.IsGo) { 'opencode-go' } else { Get-LimitKey $model }
    Set-OrchLimit $key $o.Until
    Write-Event $j.orch @{ ev = 'usage_limit'; id = $j.id; model = $model; key = $key; until = $o.Until.ToString('o') }
    $lastQuota = $o; $lastQuota.Model = $model
  } elseif ($o.Kind -eq 'stop') {
    Save-BlockedResult "$model stopped without a result (no other model tried: it would spend more on the same brief)" $o.Reason
    break
  }
  $i++
}
if (-not (Test-Path $j.result) -and $lastQuota) {
  Save-BlockedResult "usage limit reached on $($lastQuota.Model); resets at $($lastQuota.Until.ToString('HH:mm'))" ("$($lastQuota.Reason) Use a free model (/orchestrate:models free) or wait for the reset.")
} elseif (-not (Test-Path $j.result) -and @($j.models | Where-Object { Get-ModelLimit $_ }).Count -eq @($j.models).Count) {
  Save-BlockedResult 'every model for this task is at its usage limit' 'Use a free model (/orchestrate:models free) or wait for the reset.'
}
