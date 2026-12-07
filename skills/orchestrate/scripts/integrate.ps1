<#
Bring a -Worktree task's work home.
  (default)  commit the worktree's changes on branch orch/<Id>, merge it (--no-ff) into the current branch,
             then remove the worktree and branch. On a merge conflict the merge is aborted and everything kept.
  -NoMerge   only commit on orch/<Id> (review with: git diff HEAD...orch/<Id>), keep the worktree
  -Discard   throw the work away: remove worktree and branch
  -Force     integrate even though the worker still looks alive (cancel.ps1 it first if you can),
             and integrate even though verify.ps1 has not cleared the task
Gate: unless results/<Id>.check starts with "CHECK: pass" or "CHECK: none", nothing is integrated.
Post-merge: after a merge the task's check command is run again in the main tree; a FAIL is reported
             but the merge is kept (undo with: git revert -m 1 HEAD).
Safety: refuses while the worker is running; keeps the worktree whenever a git step fails, so work is never lost.
#>
param([Parameter(Mandatory)][string]$Id, [string]$Root = (Get-Location).Path, [switch]$NoMerge, [switch]$Discard, [switch]$Force)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$Root = (Resolve-Path $Root).Path
$orch = Join-Path $Root '.orch'
$meta = Get-Meta $orch $Id
if (-not $meta -or -not $meta.worktree) { throw "'$Id' is not a worktree task." }
$wt = $meta.workdir; $br = $meta.branch

$state = (Get-TaskState $orch $Id $cfg).State
if ($state -in 'running', 'stalled' -and -not $Force) {
  throw "Task '$Id' is still $state. Wait for it, or cancel.ps1 -Id $Id first (or pass -Force)."
}

function Remove-Wt { git -C $Root worktree remove --force $wt | Out-Null; git -C $Root branch -D $br | Out-Null; git -C $Root worktree prune | Out-Null }
function Stop-Kept([string]$what) {
  $why = ($script:GitErr | Select-Object -First 3) -join ' | '
  Write-Event $orch @{ ev = 'integrate'; id = $Id; action = 'error'; step = $what }
  "FAILED to $what for $Id (git exit $LASTEXITCODE): $why"
  "Nothing was deleted: worktree $wt and branch $br are kept. Fix the cause and run integrate.ps1 again."
}

# Re-run the task's check command in the MAIN tree (the merge changed it) with the worker's isolation env.
function Invoke-PostMergeCheck {
  $cmd = Get-TaskCheckCommand $orch $Id $meta   # snapshot from dispatch time, not the (worker-writable) brief
  if (-not $cmd) { return }
  if ($meta.port_base) { $env:ORCH_PORT_BASE = "$($meta.port_base)" }
  $env:ORCH_TMP = Join-Path $orch "tmp/$Id"; $env:ORCH_TASK_ID = $Id
  New-Item -ItemType Directory -Force (Join-Path $orch 'logs') | Out-Null
  $ps1 = Join-Path $orch "logs/$Id.postcheck.ps1"
  $out = Join-Path $orch "logs/$Id.postcheck.out"
  @"
`$ErrorActionPreference = 'Continue'
Set-Location -LiteralPath '$($Root.Replace("'", "''"))'
`$global:LASTEXITCODE = 0
$cmd
if (-not `$?) { if (`$LASTEXITCODE -eq 0) { exit 1 } }
exit `$LASTEXITCODE
"@ | Set-Content $ps1 -Encoding utf8
  $sp = @{ FilePath = $script:PsExe; ArgumentList = "-NoProfile -ExecutionPolicy Bypass -File `"$ps1`""; PassThru = $true
    RedirectStandardOutput = $out; RedirectStandardError = "$out.err"; WorkingDirectory = $Root }
  if ($script:OnWindows) { $sp.WindowStyle = 'Hidden' }
  $p = Start-Process @sp
  $null = $p.Handle   # keeps the handle so ExitCode is available after exit (.NET quirk)
  $timedOut = -not $p.WaitForExit([int]$cfg.verify_timeout_sec * 1000)
  if ($timedOut) {
    $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'   # taskkill stderr must not abort under 5.1
    try { if ($script:OnWindows) { taskkill /PID $p.Id /T /F 2>&1 | Out-Null } else { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    catch { } finally { $ErrorActionPreference = $eap }
  }
  $code = if ($timedOut) { $null } else { $p.ExitCode }
  $tail = @(Get-Content $out, "$out.err" -Tail 3 -ErrorAction SilentlyContinue | Where-Object { $_.Trim() }) -join ' | '
  if ($tail.Length -gt 220) { $tail = $tail.Substring(0, 220) + '...' }
  if (-not $timedOut -and $code -eq 0) {
    Write-Event $orch @{ ev = 'integrate/postcheck'; id = $Id; result = 'pass'; cmd = $cmd }
    'POST-MERGE CHECK: pass'
  } else {
    Write-Event $orch @{ ev = 'integrate/postcheck'; id = $Id; result = 'fail'; exit = $code; cmd = $cmd }
    if ($timedOut) { "POST-MERGE CHECK: FAIL (timed out after $($cfg.verify_timeout_sec)s) :: $tail" }
    else { "POST-MERGE CHECK: FAIL (exit $code) :: $tail" }
    'the merge is kept; to undo it: git revert -m 1 HEAD'
  }
}

if ($Discard) { Remove-Wt; Write-Event $orch @{ ev = 'integrate'; id = $Id; action = 'discard' }; if (-not $env:ORCH_NO_BOARD) { try { & "$PSScriptRoot/board.ps1" -Root $Root | Out-Null } catch { } }; "DISCARDED $Id (worktree and $br removed)"; return }
if (-not (Test-Path $wt)) { throw "Worktree $wt no longer exists." }

# Gate: only integrate work that verify.ps1 has cleared (.check starts with CHECK: pass / CHECK: none).
if (-not $Force) {
  $chkPath = Join-Path $orch "results/$Id.check"
  $line = ''
  if (Test-Path $chkPath) { $line = (@(Get-Content $chkPath -ErrorAction SilentlyContinue | Select-Object -First 1) -join '').Trim() }
  if ($line -notmatch '^CHECK: (pass|none)') {
    $why = if ($line) { $line } else { 'no check yet, run wait.ps1/verify.ps1' }
    Write-Event $orch @{ ev = 'integrate'; id = $Id; action = 'unverified'; check = $why }
    "NOT VERIFIED ${Id}: $why; pass -Force to integrate anyway"
    exit 1
  }
}

$summary = ''
$res = Join-Path $orch "results/$Id.md"
if (Test-Path $res) { $summary = ((Get-Content $res | Where-Object { $_ -match '^SUMMARY:' } | Select-Object -First 1) -replace '^SUMMARY:\s*', '') }

git -C $wt add -A | Out-Null
if ($LASTEXITCODE -ne 0) { Stop-Kept 'stage changes'; return }
$pending = git -C $wt diff --cached --name-only
if ($pending) {
  $msg = "orch($Id): " + $(if ($summary) { $summary.Substring(0, [Math]::Min(68, $summary.Length)) } else { 'worker changes' })
  git -C $wt -c user.name="orchestrate" -c user.email="orchestrate@localhost" commit -q -m $msg -m "Worker: $($meta.agent) ($($meta.model))" | Out-Null
  if ($LASTEXITCODE -ne 0) { Stop-Kept 'commit (a hook or commit signing may have refused it)'; return }
}
# Never delete a worktree that still holds uncommitted work.
$left = @(git -C $wt status --porcelain)
if ($LASTEXITCODE -ne 0) { Stop-Kept 'read worktree status'; return }
if ($left.Count) { "UNCOMMITTED changes remain in $wt ($($left.Count) file(s)); nothing was deleted. Inspect it and run integrate.ps1 again."; return }

$ahead = git -C $Root rev-list --count "HEAD..$br"
if ($LASTEXITCODE -ne 0 -or "$ahead" -notmatch '^\d+$') { Stop-Kept "count commits on $br"; return }
if ([int]$ahead -eq 0) { Remove-Wt; Write-Event $orch @{ ev = 'integrate'; id = $Id; action = 'empty' }; "NOTHING TO MERGE for $Id (no changes); worktree removed"; return }
if ($NoMerge) { "COMMITTED $Id on $br ($ahead commit(s)). Review: git diff HEAD...$br"; return }

git -C $Root merge --no-ff -q -m "Merge $br" $br | Out-Null
if ($LASTEXITCODE -ne 0) {
  $code = $LASTEXITCODE; $err = $script:GitErr
  $conf = @(git -C $Root diff --name-only --diff-filter=U)
  if ($conf.Count) {
    git -C $Root merge --abort | Out-Null
    Write-Event $orch @{ ev = 'integrate'; id = $Id; action = 'conflict' }
    "CONFLICT merging $br in: $($conf -join ', '). Merge aborted; branch and worktree kept. Resolve manually or brief a fix task."
  } else {
    # not a conflict: e.g. local changes in the main tree would be overwritten, or no git identity
    $cur = git -C $Root branch --show-current
    $script:GitErr = $err; $global:LASTEXITCODE = $code
    Stop-Kept "merge $br into $cur"
  }
  return
}
Remove-Wt
Write-Event $orch @{ ev = 'integrate'; id = $Id; action = 'merged' }
if (-not $env:ORCH_NO_BOARD) { try { & "$PSScriptRoot/board.ps1" -Root $Root | Out-Null } catch { } }   # keep .orch/board.md current
"MERGED $br into $(git -C $Root branch --show-current) ($ahead commit(s)); worktree removed"
Invoke-PostMergeCheck
