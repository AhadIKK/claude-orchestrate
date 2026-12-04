<#
Bring a -Worktree task's work home.
  (default)  commit the worktree's changes on branch orch/<Id>, merge it (--no-ff) into the current branch,
             then remove the worktree and branch. On a merge conflict the merge is aborted and everything kept.
  -NoMerge   only commit on orch/<Id> (review with: git diff HEAD...orch/<Id>), keep the worktree
  -Discard   throw the work away: remove worktree and branch
#>
param([Parameter(Mandatory)][string]$Id, [string]$Root = (Get-Location).Path, [switch]$NoMerge, [switch]$Discard)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/lib.ps1"
$Root = (Resolve-Path $Root).Path
$orch = Join-Path $Root '.orch'
$meta = Get-Meta $orch $Id
if (-not $meta -or -not $meta.worktree) { throw "'$Id' is not a worktree task." }
$wt = $meta.workdir; $br = $meta.branch

function Remove-Wt { git -C $Root worktree remove --force $wt 2>&1 | Out-Null; git -C $Root branch -D $br 2>&1 | Out-Null; git -C $Root worktree prune 2>&1 | Out-Null }

if ($Discard) { Remove-Wt; Write-Event $orch @{ ev = 'integrate'; id = $Id; action = 'discard' }; "DISCARDED $Id (worktree and $br removed)"; return }
if (-not (Test-Path $wt)) { throw "Worktree $wt no longer exists." }

$summary = ''
$res = Join-Path $orch "results/$Id.md"
if (Test-Path $res) { $summary = ((Get-Content $res | Where-Object { $_ -match '^SUMMARY:' } | Select-Object -First 1) -replace '^SUMMARY:\s*', '') }
git -C $wt add -A 2>&1 | Out-Null
$pending = git -C $wt diff --cached --name-only
if ($pending) {
  $msg = "orch($Id): " + $(if ($summary) { $summary.Substring(0, [Math]::Min(68, $summary.Length)) } else { 'worker changes' })
  git -C $wt -c user.name="orchestrate" -c user.email="orchestrate@localhost" commit -q -m $msg -m "Worker: $($meta.agent) ($($meta.model))" 2>&1 | Out-Null
}
$ahead = git -C $Root rev-list --count "HEAD..$br" 2>$null
if ([int]$ahead -eq 0) { Remove-Wt; "NOTHING TO MERGE for $Id (no changes); worktree removed"; return }
if ($NoMerge) { "COMMITTED $Id on $br ($ahead commit(s)). Review: git diff HEAD...$br"; return }

git -C $Root merge --no-ff -q -m "Merge $br" $br 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) {
  $conf = git -C $Root diff --name-only --diff-filter=U
  git -C $Root merge --abort 2>&1 | Out-Null
  Write-Event $orch @{ ev = 'integrate'; id = $Id; action = 'conflict' }
  "CONFLICT merging $br in: $($conf -join ', '). Merge aborted; branch and worktree kept. Resolve manually or brief a fix task."
  return
}
Remove-Wt
Write-Event $orch @{ ev = 'integrate'; id = $Id; action = 'merged' }
"MERGED $br into $(git -C $Root branch --show-current) ($ahead commit(s)); worktree removed"
