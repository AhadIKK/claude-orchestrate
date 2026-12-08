<#
Independent check of a finished task (the worker's own STATUS is only a claim).
  CHECK: runs the first `command` on the brief's Done-when line, in the task's work directory, with a timeout.
  SCOPE: lists files changed outside the task's Scope (files owned by other concurrent tasks are not counted).
Writes .orch/results/<Id>.check and prints its two lines.
#>
param([Parameter(Mandatory)][string]$Id, [string]$Root = (Get-Location).Path, [switch]$NoRun)
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$Root = (Resolve-Path $Root).Path
$orch = Join-Path $Root '.orch'
$brief = Join-Path $orch "tasks/$Id.md"
$meta = Get-Meta $orch $Id
if (-not $meta) { throw "No dispatch record for '$Id'." }
# One JSON line per verification in the cross-project history (route.ps1 reads it). Never breaks verify.
function Add-VerifyHistory([string]$checkLine, [string]$scopeLine) {
  try {
    . "$PSScriptRoot/kind.ps1"
    $hist = Get-HistoryPath
    $dir = Split-Path $hist -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    $chk = if ($checkLine -match '^CHECK: pass') { 'pass' } elseif ($checkLine -match 'timed out') { 'timeout' }
           elseif ($checkLine -match '^CHECK: FAIL') { 'fail' } else { 'none' }
    $scp = if ($scopeLine -match '^SCOPE: ok') { 'ok' } elseif ($scopeLine -match '^SCOPE: (OUTSIDE|VIOLATION)') { 'outside' } else { 'unknown' }
    $snap = if ($meta.PSObject.Properties['scope']) { @($meta.scope | Where-Object { $_ }) } else { $null }
    $kind = Get-TaskKind $brief $snap ([bool]$meta.readonly)
    $mins = $null
    try {
      $res = Join-Path $orch "results/$Id.md"
      $end = if (Test-Path -LiteralPath $res) { (Get-Item -LiteralPath $res).LastWriteTime } else { Get-Date }
      $mins = [math]::Round(($end - [datetime]$meta.started).TotalMinutes, 1)
    } catch { }
    $rec = [ordered]@{ t = (Get-Date).ToString('o'); project = (Split-Path $Root -Leaf); root = $Root; id = $Id; agent = "$($meta.agent)"
      model = "$($meta.model)"; kind = $kind; check = $chk; scope = $scp; minutes = $mins; readonly = [bool]$meta.readonly }
    $line = ($rec | ConvertTo-Json -Compress) + "`n"
    [IO.File]::AppendAllText($hist, $line, (New-Object System.Text.UTF8Encoding($false)))
  } catch { }
}

$wtMissing = $null
if ($meta.workdir -and (Test-Path $meta.workdir)) { $workdir = $meta.workdir }
elseif ($meta.worktree) { $wtMissing = if ($meta.workdir) { "$($meta.workdir)" } else { '(no workdir recorded)' }; $workdir = $null }
else { $workdir = $Root }

if ($wtMissing) {
  # a worktree task's results live only in its worktree: checking the repo root instead would be meaningless
  $check = "CHECK: FAIL (worktree missing: $wtMissing)"
  $scopeLine = 'SCOPE: unknown (worktree missing)'
  $lines = @($check, $scopeLine)
  $lines | Set-Content (Join-Path $orch "results/$Id.check") -Encoding utf8
  Write-Event $orch @{ ev = 'verify'; id = $Id; check = $check; scope = $scopeLine }
  Add-VerifyHistory $check $scopeLine
  $lines
  return
}

# ---------- CHECK ----------
$check = 'CHECK: none (no `command` on the Done-when line)'
$cmd = Get-TaskCheckCommand $orch $Id $meta   # snapshot from dispatch time, not the (worker-writable) brief
if ($cmd -and -not $NoRun) {
  # same runtime environment the worker had
  if ($meta.port_base) { $env:ORCH_PORT_BASE = "$($meta.port_base)" }
  $env:ORCH_TMP = Join-Path $orch "tmp/$Id"; $env:ORCH_TASK_ID = $Id
  $ps1 = Join-Path $orch "logs/$Id.verify.ps1"
  $out = Join-Path $orch "logs/$Id.verify.out"
  @"
`$ErrorActionPreference = 'Continue'
Set-Location -LiteralPath '$($workdir.Replace("'", "''"))'
`$global:LASTEXITCODE = 0
$cmd
if (-not `$?) { if (`$LASTEXITCODE -eq 0) { exit 1 } }
exit `$LASTEXITCODE
"@ | Set-Content $ps1 -Encoding utf8
  $sp = @{ FilePath = $script:PsExe; ArgumentList = "-NoProfile -ExecutionPolicy Bypass -File `"$ps1`""; PassThru = $true
    RedirectStandardOutput = $out; RedirectStandardError = "$out.err"; WorkingDirectory = $workdir }
  if ($script:OnWindows) { $sp.WindowStyle = 'Hidden' }
  $p = Start-Process @sp
  $null = $p.Handle   # keeps the handle so ExitCode is available after exit (.NET quirk)
  if (-not $p.WaitForExit([int]$cfg.verify_timeout_sec * 1000)) {
    if ($script:OnWindows) { taskkill /PID $p.Id /T /F 2>&1 | Out-Null } else { Stop-Process -Id $p.Id -Force }
    $check = "CHECK: FAIL (timed out after $($cfg.verify_timeout_sec)s) ``$cmd``"
  } else {
    $code = $p.ExitCode
    if ($code -eq 0) { $check = "CHECK: pass ``$cmd``" }
    else {
      $tail = @(Get-Content $out, "$out.err" -Tail 3 -ErrorAction SilentlyContinue | Where-Object { $_.Trim() }) -join ' | '
      if ($tail.Length -gt 220) { $tail = $tail.Substring(0, 220) + '...' }
      $check = "CHECK: FAIL (exit $code) ``$cmd`` :: $tail"
    }
  }
} elseif ($cmd) { $check = "CHECK: skipped ``$cmd``" }

# ---------- SCOPE ----------
$mine = if ($meta.readonly) { @() } else { @(Get-TaskScope $orch $Id $meta) }
$started = [datetime]$meta.started
$resFile = Join-Path $orch "results/$Id.md"
$others = @()
if (-not $meta.worktree) {
  # scopes of other tasks that overlapped in time in the shared tree
  Get-ChildItem "$orch/logs" -Filter '*.meta.json' | ForEach-Object {
    $m = Get-Content $_.FullName -Raw | ConvertFrom-Json
    if ($m.id -eq $Id -or $m.worktree) { return }
    $r = Join-Path $orch "results/$($m.id).md"
    if (-not (Test-Path $r) -or (Get-Item $r).LastWriteTime -ge $started) { $others += @(Get-TaskScope $orch $m.id $m) }
  }
}
# worktree tasks: also audit what the worker committed on its branch since dispatch. Not in the shared tree,
# where the advisor commits too and those commits are not the worker's.
$baseSha = if ($meta.worktree -and $meta.PSObject.Properties['base_sha'] -and $meta.base_sha) { "$($meta.base_sha)".Trim() } else { '' }
$changed = @(Get-ChangedFiles $workdir $started $cfg -AllGitChanges:([bool]$meta.worktree) -BaseSha $baseSha)
$gitErr = $script:ChangedFilesError
$declared = @()
if (Test-Path $resFile) {
  $fl = (Get-Content $resFile | Where-Object { $_ -match '^FILES:' } | Select-Object -First 1) -replace '^FILES:\s*', ''
  if ($fl -and $fl -notmatch '^(none|unknown|n/a|-)\s*$') { $declared = $fl -split ',' | ForEach-Object { ConvertTo-RelPath $_ } | Where-Object { $_ -and $_ -notmatch '^\.orch/' } }
}
function Get-GitBlobHashes([string]$dir, [string[]]$paths) {
  $map = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)
  $idx = 0
  while ($idx -lt $paths.Length) {
    $batch = New-Object System.Collections.Generic.List[string]
    $chars = 0
    while ($idx -lt $paths.Length -and $batch.Count -lt 100 -and ($batch.Count -eq 0 -or ($chars + $paths[$idx].Length + 3) -le 16000)) {
      $batch.Add($paths[$idx])
      $chars += $paths[$idx].Length + 3
      $idx++
    }
    $arr = $batch.ToArray()
    $out = @(git -C $dir hash-object -- @arr | Where-Object { $_ -and "$_".Trim() })
    if ($LASTEXITCODE -eq 0 -and $out.Count -eq $arr.Length) {
      for ($j = 0; $j -lt $arr.Length; $j++) { $map[$arr[$j]] = $out[$j].Trim() }
    } else {
      foreach ($p in $arr) {
        $one = @(git -C $dir hash-object -- $p | Where-Object { $_ -and "$_".Trim() })
        if ($LASTEXITCODE -eq 0 -and $one.Count -eq 1) { $map[$p] = $one[0].Trim() }
      }
    }
  }
  return $map
}

$candidates = @(($changed + $declared) | Sort-Object -Unique)
$unchangedComparer = if ($script:OnWindows) { [System.StringComparer]::OrdinalIgnoreCase } else { [System.StringComparer]::Ordinal }
$unchangedBaseline = New-Object 'System.Collections.Generic.HashSet[string]' ($unchangedComparer)
if (-not $meta.worktree -and $meta.PSObject.Properties['baseline'] -and $meta.baseline) {
  $baseExact = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)
  $baseCI = if ($script:OnWindows) { New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::OrdinalIgnoreCase) } else { $null }
  $baseOrigKey = if ($script:OnWindows) { New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::OrdinalIgnoreCase) } else { $null }
  foreach ($prop in $meta.baseline.PSObject.Properties) {
    $k = "$($prop.Name)".Replace('\', '/')
    $v = "$($prop.Value)"
    $baseExact[$k] = $v
    if ($baseCI -and -not $baseCI.ContainsKey($k)) { $baseCI[$k] = $v; $baseOrigKey[$k] = $k }
  }
  if ($baseExact.Count -gt 0 -and $candidates.Count -gt 0) {
    $toHash = New-Object System.Collections.Generic.List[string]
    $expected = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)
    $diskKey = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)
    foreach ($p in $candidates) {
      $val = $null
      $actualKey = $p
      if ($baseExact.TryGetValue($p, [ref]$val)) { }
      elseif ($baseCI -and $baseCI.TryGetValue($p, [ref]$val)) { $actualKey = $baseOrigKey[$p] }
      else { continue }
      $full = Join-Path $workdir $actualKey
      if (-not (Test-Path -LiteralPath $full)) {
        if ($val -eq 'deleted') { $null = $unchangedBaseline.Add($p) }
      } elseif (Test-Path -LiteralPath $full -PathType Leaf) {
        if ($val -ne 'deleted') {
          $expected[$p] = $val
          $diskKey[$p] = $actualKey
          $toHash.Add($actualKey)
        }
      }
    }
    if ($toHash.Count -gt 0) {
      $uniqueToHash = @($toHash.ToArray() | Select-Object -Unique)
      $curHashes = Get-GitBlobHashes $workdir $uniqueToHash
      foreach ($p in $expected.Keys) {
        $dk = $diskKey[$p]
        if ($curHashes.ContainsKey($dk) -and $curHashes[$dk] -eq $expected[$p]) {
          $null = $unchangedBaseline.Add($p)
        }
      }
    }
  }
}

$changed = @($changed | Where-Object { -not $unchangedBaseline.Contains($_) })
$outside = @($candidates | Where-Object {
  -not $unchangedBaseline.Contains($_) -and -not (Test-InScope $_ $mine) -and -not (Test-InScope $_ $others) })
$scopeLine = if ($outside.Count) {
  $list = ($outside | Select-Object -First 8) -join ', '; if ($outside.Count -gt 8) { $list += " (+$($outside.Count - 8) more)" }
  if ($meta.readonly) { "SCOPE: VIOLATION read-only task changed: $list" } else { "SCOPE: OUTSIDE scope: $list" }
} elseif ($gitErr) {
  $e = ("$gitErr" -replace '\s+', ' ').Trim(); if ($e.Length -gt 150) { $e = $e.Substring(0, 150) }
  "SCOPE: unknown (git error: $e)"
} else { "SCOPE: ok ($($changed.Count) changed file(s)$(if ($meta.worktree) { ' in worktree' }))" }

$lines = @($check, $scopeLine)
$lines | Set-Content (Join-Path $orch "results/$Id.check") -Encoding utf8
Write-Event $orch @{ ev = 'verify'; id = $Id; check = $check; scope = $scopeLine }
Add-VerifyHistory $check $scopeLine
$lines
