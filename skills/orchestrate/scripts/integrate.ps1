<#
Bring a -Worktree task's work home.
  (default)  commit the worktree's changes on branch orch/<Id>, merge it (--no-ff) into the current branch,
             then remove the worktree and branch. On a merge conflict the merge is aborted and everything kept.
  -NoMerge   only commit on orch/<Id> (review with: git diff HEAD...orch/<Id>), keep the worktree
  -Discard   throw the work away: remove worktree and branch
  -Force     integrate even though the worker still looks alive (cancel.ps1 it first if you can)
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

if ($Discard) { Remove-Wt; Write-Event $orch @{ ev = 'integrate'; id = $Id; action = 'discard' }; try { & "$PSScriptRoot/board.ps1" -Root $Root | Out-Null } catch { }; "DISCARDED $Id (worktree and $br removed)"; return }
if (-not (Test-Path $wt)) { throw "Worktree $wt no longer exists." }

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
try { & "$PSScriptRoot/board.ps1" -Root $Root | Out-Null } catch { }   # keep .orch/board.md current
"MERGED $br into $(git -C $Root branch --show-current) ($ahead commit(s)); worktree removed"
