# Regression test for the integrate.ps1 verification gate and post-merge check:
#   1. .check starting with CHECK: FAIL -> refused, nothing committed or merged; -Force overrides
#   2. no .check yet -> refused with a pointer to wait.ps1/verify.ps1; -NoMerge is gated too; -Discard is not
#   3. CHECK: pass -> merges and the check is re-run in the MAIN tree (isolation env: ORCH_TASK_ID/ORCH_TMP/ORCH_PORT_BASE)
#   4. a check that passes in the worktree but fails in the merged main tree -> POST-MERGE CHECK: FAIL, merge kept
# Worktrees and metas are built by hand (verify.ps1 writes .check in scenario 4). No real agents.
# Runs on Windows PowerShell 5.1 and PowerShell 7.  Usage: pwsh -NoProfile -File tests/test-integrate-gate.ps1
. "$PSScriptRoot/_lib/harness.ps1"

Use-MockAgent -Settings @{ verify_timeout_sec = 60 }

function New-GateRepo {
  $r = New-TestRepo
  Invoke-TestGit $r config user.name test | Out-Null
  Invoke-TestGit $r config user.email test@example.invalid | Out-Null
  $r
}

# A finished worktree task with an uncommitted in-scope a.txt, the meta integrate.ps1 reads, and (optionally) a .check.
function New-WorktreeTask([string]$repo, [string]$id, [string]$checkCmd, [string[]]$checkLines, [int]$portBase = 0) {
  $orch = Join-Path $repo '.orch'
  foreach ($d in 'logs', 'results') { New-Item -ItemType Directory -Force (Join-Path $orch $d) | Out-Null }
  $wt = Join-Path "$repo.orch-worktrees" $id
  New-Item -ItemType Directory -Force (Split-Path $wt -Parent) | Out-Null
  Invoke-TestGit $repo worktree add -q -b "orch/$id" $wt | Out-Null
  Set-Content (Join-Path $wt 'a.txt') "from-$id" -Encoding ascii
  $meta = [ordered]@{
    id = $id; agent = 'mock'; model = 'test'; worktree = $true; workdir = $wt; branch = "orch/$id"
    scope = @('a.txt'); started = (Get-Date).AddMinutes(-1).ToString('o')
    base_sha = "$(Invoke-TestGit $repo rev-parse HEAD)".Trim()
  }
  if ($checkCmd) { $meta['check_cmd'] = $checkCmd }
  if ($portBase) { $meta['port_base'] = $portBase }
  ($meta | ConvertTo-Json -Depth 5) | Set-Content (Join-Path $orch "logs/$id.meta.json") -Encoding utf8
  Set-Content (Join-Path $orch "results/$id.md") @('STATUS: done', "SUMMARY: gate test $id", 'FILES: a.txt', 'VERIFY: none', 'NOTES: none') -Encoding utf8
  if ($checkLines) { Set-Content (Join-Path $orch "results/$id.check") $checkLines -Encoding utf8 }
  $wt
}
function Get-BranchCount([string]$repo, [string]$id) {
  (@(Invoke-TestGit $repo rev-list --count "HEAD..orch/$id") -join '').Trim()
}
function Get-EventText([string]$repo) {
  $f = Join-Path $repo '.orch/events.jsonl'
  if (Test-Path $f) { Get-Content $f -Raw } else { '' }
}

try {
  # (1) a failed CHECK is refused; -Force overrides and the post-merge check reports its own failure
  Write-Host '-- failing check refused; -Force overrides'
  $repo = New-GateRepo
  $wt = New-WorktreeTask $repo 'g1' 'Write-Output "boom"; exit 1' @('CHECK: FAIL (exit 1) `Write-Output "boom"; exit 1` :: boom', 'SCOPE: ok (1 changed file(s) in worktree)')
  $out = Invoke-Orch integrate.ps1 -Id g1 -Root $repo
  Assert-Contains $out 'NOT VERIFIED g1: CHECK: FAIL' 'failing check refused'
  Assert-Contains $out 'pass -Force to integrate anyway' 'refusal explains -Force'
  Assert-True (-not (Test-Path (Join-Path $repo 'a.txt'))) 'refused: main tree untouched'
  Assert-True (Test-Path $wt) 'refused: worktree kept'
  Assert-True ((Get-BranchCount $repo 'g1') -eq '0') 'refused: nothing committed on the branch' "(got $(Get-BranchCount $repo 'g1'))"
  Assert-Contains (Get-EventText $repo) 'unverified' 'refusal event written'

  $out = Invoke-Orch integrate.ps1 -Id g1 -Root $repo -Force
  Assert-Contains $out 'MERGED orch/g1' '-Force overrides the gate'
  Assert-Contains $out 'POST-MERGE CHECK: FAIL (exit 1)' 'post-merge check failure reported'
  Assert-Contains $out ':: boom' 'post-merge failure shows the output tail'
  Assert-Contains $out 'the merge is kept; to undo it: git revert -m 1 HEAD' 'revert hint printed'
  Assert-True ((Test-Path (Join-Path $repo 'a.txt')) -and ((Get-Content (Join-Path $repo 'a.txt') -Raw) -match 'from-g1')) 'forced merge landed in the main tree'
  Assert-True (-not (Test-Path $wt)) 'worktree removed after the forced merge'
  Assert-Contains (Get-EventText $repo) 'integrate/postcheck' 'postcheck event written'

  # (2) no .check at all is refused (also -NoMerge); -Discard still works
  Write-Host '-- unverified task refused'
  $repo = New-GateRepo
  $wt = New-WorktreeTask $repo 'g2' 'exit 0' $null
  $out = Invoke-Orch integrate.ps1 -Id g2 -Root $repo
  Assert-Contains $out 'NOT VERIFIED g2: no check yet, run wait.ps1/verify.ps1' 'unverified task refused with a pointer to verify'
  Assert-Contains $out 'pass -Force to integrate anyway' 'unverified refusal explains -Force'
  Assert-True (-not (Test-Path (Join-Path $repo 'a.txt'))) 'unverified: main tree untouched'
  Assert-True (Test-Path $wt) 'unverified: worktree kept'
  Assert-True ((Get-BranchCount $repo 'g2') -eq '0') 'unverified: nothing committed on the branch'
  $out = Invoke-Orch integrate.ps1 -Id g2 -Root $repo -NoMerge
  Assert-Contains $out 'NOT VERIFIED g2' '-NoMerge is gated too'
  Assert-True ((Get-BranchCount $repo 'g2') -eq '0') '-NoMerge refusal committed nothing'
  $out = Invoke-Orch integrate.ps1 -Id g2 -Root $repo -Discard
  Assert-Contains $out 'DISCARDED g2' '-Discard is not gated'
  Assert-True (-not (Test-Path $wt)) '-Discard removed the worktree'

  # (3) CHECK: pass -> merge + post-merge check in the main tree with the worker's isolation env
  Write-Host '-- verified task merges, post-merge check passes'
  $repo = New-GateRepo
  $cmd = 'Set-Content -LiteralPath postcheck-env.txt -Value "$env:ORCH_TASK_ID|$env:ORCH_TMP|$env:ORCH_PORT_BASE"'
  $wt = New-WorktreeTask $repo 'g3' $cmd @('CHECK: pass `Set-Content -LiteralPath postcheck-env.txt ...`', 'SCOPE: ok (1 changed file(s) in worktree)') 20120
  $out = Invoke-Orch integrate.ps1 -Id g3 -Root $repo
  Assert-Contains $out 'MERGED orch/g3' 'verified task merges'
  Assert-Contains $out 'POST-MERGE CHECK: pass' 'post-merge check pass printed'
  Assert-NotContains $out 'POST-MERGE CHECK: FAIL' 'no post-merge failure for a passing check'
  $envFile = Join-Path $repo 'postcheck-env.txt'
  Assert-True (Test-Path $envFile) 'post-merge check ran in the main tree'
  if (Test-Path $envFile) {
    $envText = Get-Content $envFile -Raw
    Assert-Contains $envText 'g3' 'ORCH_TASK_ID set for the post-merge check'
    Assert-True ($envText -match 'tmp[\\/]g3') 'ORCH_TMP set for the post-merge check' "($envText)"
    Assert-Contains $envText '20120' 'ORCH_PORT_BASE set for the post-merge check'
  }
  Assert-True (-not (Test-Path $wt)) 'worktree removed after the merge'

  # (4) verify passes in the worktree; the merged main tree makes the same check fail
  Write-Host '-- check that fails only after the merge'
  $repo = New-GateRepo
  $cmd = 'Write-Output "main tree differs"; if (Test-Path main-only.txt) { exit 3 } else { exit 0 }'
  $wt = New-WorktreeTask $repo 'g4' $cmd $null
  $out = Invoke-Orch verify.ps1 -Id g4 -Root $repo
  Assert-Contains $out 'CHECK: pass' 'check passes in the worktree before the merge'
  $out = Invoke-Orch integrate.ps1 -Id g4 -Root $repo
  Assert-Contains $out 'MERGED orch/g4' 'verified task merges'
  Assert-Contains $out 'POST-MERGE CHECK: pass' 'same check passes in the unchanged main tree'
  # second task: the check depends on a file that exists only in the main tree
  $repo2 = New-GateRepo
  $wt2 = New-WorktreeTask $repo2 'g5' $cmd $null
  $out = Invoke-Orch verify.ps1 -Id g5 -Root $repo2
  Assert-Contains $out 'CHECK: pass' 'check passes in the g5 worktree'
  Set-Content (Join-Path $repo2 'main-only.txt') 'appeared after verify' -Encoding ascii
  $out = Invoke-Orch integrate.ps1 -Id g5 -Root $repo2
  Assert-Contains $out 'MERGED orch/g5' 'the merge itself still succeeds'
  Assert-Contains $out 'POST-MERGE CHECK: FAIL (exit 3)' 'post-merge failure detected in the main tree'
  Assert-Contains $out ':: main tree differs' 'post-merge failure shows the output tail'
  Assert-Contains $out 'the merge is kept; to undo it: git revert -m 1 HEAD' 'merge kept and revert hint printed'
  Assert-True ((Test-Path (Join-Path $repo2 'a.txt')) -and ((Get-Content (Join-Path $repo2 'a.txt') -Raw) -match 'from-g5')) 'merge kept after the post-merge failure'
  Assert-True (-not (Test-Path $wt2)) 'worktree removed after the merge'
  Assert-Contains (Get-EventText $repo2) '"integrate/postcheck"' 'postcheck event written on failure'
} finally {
  Remove-TestRepos
}
Complete-Test 'integrate gate (refuse unverified/failed, -Force, post-merge check)'
