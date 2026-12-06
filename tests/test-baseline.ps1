# Tests for 1207-baseline: dirty files already present at dispatch are recorded in meta.baseline
# and excluded from OUTSIDE scope / read-only VIOLATION when their content (or deleted state) is unchanged.
# Runs on Windows PowerShell 5.1 and PowerShell 7 (pwsh).
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/_lib/harness.ps1"

function Wait-Result([string]$Repo, [string]$Id, [int]$Seconds = 60) {
  $res = Join-Path $Repo ".orch/results/$Id.md"
  $null = Wait-Until {
    if (-not (Test-Path $res)) { return $false }
    $text = Get-Content $res -Raw -ErrorAction SilentlyContinue
    [bool](($text -match '(?m)^STATUS:') -and ($text -match '(?m)^SUMMARY:'))
  } $Seconds
  Test-Path $res
}

function Get-GitHash([string]$Repo, [string]$RelPath) {
  $git = (Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
  $out = & $git -C $Repo hash-object -- $RelPath 2>$null
  "$($out -join '')".Trim()
}

try {
  Use-MockAgent

  # ---- 1. Baseline capture (modified, untracked, deleted, ignored) + unchanged rewrite + odd mtime + old mtime ----
  $repo = New-TestRepo
  Set-Content (Join-Path $repo 'dirty-mod.txt') 'base mod' -Encoding ascii
  Set-Content (Join-Path $repo 'dirty-del.txt') 'base del' -Encoding ascii
  Set-Content (Join-Path $repo 'dirty-odd-mtime.txt') 'base odd' -Encoding ascii
  Set-Content (Join-Path $repo 'dirty-old-mtime.txt') 'base old' -Encoding ascii
  Invoke-TestGit $repo add -A | Out-Null
  Invoke-TestGit $repo commit -q -m files | Out-Null

  # Make files dirty BEFORE dispatch
  Set-Content (Join-Path $repo 'dirty-mod.txt') 'dirty v1' -Encoding ascii
  Remove-Item (Join-Path $repo 'dirty-del.txt') -Force
  New-Item -ItemType Directory -Force (Join-Path $repo 'sub') | Out-Null
  Set-Content (Join-Path $repo 'sub/dirty-untracked.txt') 'untracked v1' -Encoding ascii
  Set-Content (Join-Path $repo 'dirty-odd-mtime.txt') 'dirty odd' -Encoding ascii
  (Get-Item (Join-Path $repo 'dirty-odd-mtime.txt')).LastWriteTime = (Get-Date).AddHours(2)
  Set-Content (Join-Path $repo 'dirty-old-mtime.txt') 'dirty old' -Encoding ascii
  (Get-Item (Join-Path $repo 'dirty-old-mtime.txt')).LastWriteTime = (Get-Date).AddMinutes(-10)
  # Ignored by config.json ignore list (node_modules) even when not in .gitignore
  New-Item -ItemType Directory -Force (Join-Path $repo 'node_modules') | Out-Null
  Set-Content (Join-Path $repo 'node_modules/ignored.js') 'ignored' -Encoding ascii

  New-Brief $repo 'b1' @('Goal: edit in-scope file while dirty files exist', 'Mock: ok', 'Scope: src/in.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id b1 -Root $repo
  Assert-Contains $out 'DISPATCHED mock b1' '1: dispatch succeeded'
  Assert-True (Wait-Result $repo 'b1') '1: mock worker wrote result'

  $meta1 = Get-Content (Join-Path $repo '.orch/logs/b1.meta.json') -Raw | ConvertFrom-Json
  Assert-True ($null -ne $meta1.baseline) '1: meta.baseline is recorded'
  $hMod = Get-GitHash $repo 'dirty-mod.txt'
  $hUntracked = Get-GitHash $repo 'sub/dirty-untracked.txt'
  Assert-True ($meta1.baseline.'dirty-mod.txt' -eq $hMod) '1: baseline records modified file blob hash'
  Assert-True ($meta1.baseline.'sub/dirty-untracked.txt' -eq $hUntracked) '1: baseline records untracked file blob hash'
  Assert-True ($meta1.baseline.'dirty-del.txt' -eq 'deleted') '1: baseline maps deleted file to "deleted"'
  Assert-True ($null -eq $meta1.baseline.PSObject.Properties['node_modules/ignored.js']) '1: baseline skips config ignore paths'

  # Rewrite dirty files with identical content (bumping mtime after dispatch)
  Start-Sleep -Milliseconds 50
  Set-Content (Join-Path $repo 'dirty-mod.txt') 'dirty v1' -Encoding ascii
  Set-Content (Join-Path $repo 'sub/dirty-untracked.txt') 'untracked v1' -Encoding ascii

  $w1 = Invoke-Orch 'wait.ps1' -Ids b1 -Timeout 0 -Root $repo
  Assert-Contains $w1 'CHECK: pass' '1: CHECK passes'
  Assert-Contains $w1 'SCOPE: ok' '1: identical-content rewrite + deleted + odd mtime + old mtime -> SCOPE: ok'
  Assert-NotContains $w1 'dirty-mod.txt' '1: dirty-mod.txt not flagged'
  Assert-NotContains $w1 'dirty-untracked.txt' '1: dirty-untracked.txt not flagged'
  Assert-NotContains $w1 'dirty-del.txt' '1: dirty-del.txt not flagged'
  Assert-NotContains $w1 'dirty-odd-mtime.txt' '1: dirty-odd-mtime.txt not flagged'

  # ---- 2. Dirty baseline file actually changed by worker IS flagged ----
  New-Brief $repo 'b2' @('Goal: modify a pre-existing dirty file outside scope', 'Mock: ok', 'Scope: src/in2.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id b2 -Root $repo
  Assert-Contains $out 'DISPATCHED mock b2' '2: dispatch succeeded'
  Assert-True (Wait-Result $repo 'b2') '2: mock worker wrote result'

  # Simulate worker modifying dirty-mod.txt to different content and recreating dirty-del.txt
  Set-Content (Join-Path $repo 'dirty-mod.txt') 'dirty v2 changed' -Encoding ascii
  Set-Content (Join-Path $repo 'dirty-del.txt') 'recreated' -Encoding ascii

  $w2 = Invoke-Orch 'wait.ps1' -Ids b2 -Timeout 0 -Root $repo
  Assert-Contains $w2 'SCOPE: OUTSIDE scope:' '2: modified baseline file is flagged as OUTSIDE scope'
  Assert-Contains $w2 'dirty-mod.txt' '2: changed dirty-mod.txt is named'
  Assert-Contains $w2 'dirty-del.txt' '2: recreated dirty-del.txt is named'

  # Also test deleting a tracked baseline file that existed at dispatch
  New-Brief $repo 'b2del' @('Goal: delete a pre-existing tracked dirty file outside scope', 'Mock: ok', 'Scope: src/in2b.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id b2del -Root $repo
  Assert-True (Wait-Result $repo 'b2del') '2b: mock worker wrote result'
  Remove-Item (Join-Path $repo 'dirty-mod.txt') -Force
  $w2b = Invoke-Orch 'wait.ps1' -Ids b2del -Timeout 0 -Root $repo
  Assert-Contains $w2b 'SCOPE: OUTSIDE scope:' '2b: deleted baseline file is flagged'
  Assert-Contains $w2b 'dirty-mod.txt' '2b: deleted baseline file is named'

  # ---- 3. Read-only task: same exclusion, and real changes still trigger VIOLATION ----
  $repo3 = New-TestRepo
  Set-Content (Join-Path $repo3 'ro-dirty.txt') 'base' -Encoding ascii
  Set-Content (Join-Path $repo3 'ro-del.txt') 'base del' -Encoding ascii
  Invoke-TestGit $repo3 add -A | Out-Null
  Invoke-TestGit $repo3 commit -q -m files | Out-Null
  Set-Content (Join-Path $repo3 'ro-dirty.txt') 'dirty ro' -Encoding ascii
  Remove-Item (Join-Path $repo3 'ro-del.txt') -Force

  New-Brief $repo3 'b3' @('Goal: inspect repo read-only', 'Mock: ok', 'Scope: read-only')
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id b3 -Root $repo3 -ReadOnly
  Assert-Contains $out 'DISPATCHED mock b3' '3: readonly dispatch succeeded'
  Assert-True (Wait-Result $repo3 'b3') '3: readonly worker wrote result'
  Start-Sleep -Milliseconds 50
  Set-Content (Join-Path $repo3 'ro-dirty.txt') 'dirty ro' -Encoding ascii
  $w3 = Invoke-Orch 'wait.ps1' -Ids b3 -Timeout 0 -Root $repo3
  Assert-Contains $w3 'SCOPE: ok' '3: readonly task excludes unchanged baseline files'

  # Now actually change ro-dirty.txt and verify VIOLATION fires
  Set-Content (Join-Path $repo3 'ro-dirty.txt') 'dirty ro changed!' -Encoding ascii
  $v3 = Invoke-Orch 'verify.ps1' -Id b3 -Root $repo3 -NoRun
  Assert-Contains $v3 'SCOPE: VIOLATION read-only task changed: ro-dirty.txt' '3: readonly task flags baseline file with changed content'

  # ---- 4. Worktree task: no baseline recorded ----
  New-Brief $repo3 'b4wt' @('Goal: worktree edit', 'Mock: ok', 'Scope: wt.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id b4wt -Root $repo3 -Worktree
  Assert-Contains $out 'DISPATCHED mock b4wt' '4: worktree dispatch succeeded'
  Assert-True (Wait-Result $repo3 'b4wt') '4: worktree worker wrote result'
  $meta4 = Get-Content (Join-Path $repo3 '.orch/logs/b4wt.meta.json') -Raw | ConvertFrom-Json
  Assert-True ($null -eq $meta4.baseline) '4: worktree task does not record baseline'

  # ---- 5. Max 2000 entries cap ----
  $repo5 = New-TestRepo
  $manyDir = Join-Path $repo5 'many'
  New-Item -ItemType Directory -Force $manyDir | Out-Null
  for ($i = 1; $i -le 2005; $i++) {
    [IO.File]::WriteAllText((Join-Path $manyDir "f$i.txt"), "x$i")
  }
  New-Brief $repo5 'b5cap' @('Goal: test baseline cap', 'Mock: ok', 'Scope: in.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id b5cap -Root $repo5
  Assert-Contains $out 'DISPATCHED mock b5cap' '5: dispatch with >2000 dirty files succeeded'
  Assert-True (Wait-Result $repo5 'b5cap') '5: worker wrote result'
  $meta5 = Get-Content (Join-Path $repo5 '.orch/logs/b5cap.meta.json') -Raw | ConvertFrom-Json
  $count5 = @($meta5.baseline.PSObject.Properties).Count
  Assert-True ($count5 -eq 2000) "5: baseline is capped at 2000 entries (got $count5)"
} finally {
  Remove-TestRepos
}

Complete-Test 'test-baseline'
