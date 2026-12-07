# Tests for wait.ps1 message de-duplication and board.ps1 task-table regeneration.
#  - wait.ps1 prints messages.md "[..]" lines once (count in .orch/logs/messages.seen), not again on a second wait.
#  - board.ps1 rewrites the table between <!-- tasks:begin --> and <!-- tasks:end -->: one row per task with
#    id | agent | model | scope | state | check | worktree, and hand-written text outside the markers survives.
# Runs on Windows PowerShell 5.1 and pwsh 7; uses the mock worker, no real agents.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/_lib/harness.ps1"
Remove-Item Env:ORCH_NO_BOARD -ErrorAction SilentlyContinue   # this test checks the board

function Wait-Result([string]$Repo, [string]$Id, [int]$Seconds = 60) {
  $res = Join-Path $Repo ".orch/results/$Id.md"
  $null = Wait-Until {
    if (-not (Test-Path $res)) { return $false }
    $text = Get-Content $res -Raw -ErrorAction SilentlyContinue
    [bool](($text -match '(?m)^STATUS:') -and ($text -match '(?m)^SUMMARY:'))
  } $Seconds
  Test-Path $res
}

function Start-Task([string]$Repo, [string]$Id) {
  Invoke-Orch 'dispatch.ps1' -Agent mock -Id $Id -Root $Repo
}

function Read-Board([string]$Repo) {
  Get-Content (Join-Path $Repo '.orch/board.md') -Raw
}

function Count-Text([string]$Text, [string]$Needle) {
  ([regex]::Matches($Text, [regex]::Escape($Needle))).Count
}

try {
  Use-MockAgent
  $repo = New-TestRepo

  # Hand-written text above the marker region (the markers do not exist yet and must be appended).
  Set-Content (Join-Path $repo '.orch/board.md') "# my board`n`nNOTE: keep this hand-written text`n" -Encoding utf8

  New-Brief $repo 'b1' @('Mock: ok', 'Scope: one.txt', 'Done-when: `exit 0`')
  New-Brief $repo 'b2' @('Mock: ok', 'Scope: two.txt', 'Done-when: `exit 1`')
  Assert-Contains (Start-Task $repo 'b1') 'DISPATCHED mock b1' 'b1 dispatched'
  Assert-Contains (Start-Task $repo 'b2') 'DISPATCHED mock b2' 'b2 dispatched'
  Assert-True ((Wait-Result $repo 'b1') -and (Wait-Result $repo 'b2')) 'both mock tasks wrote a result'

  Add-Content (Join-Path $repo '.orch/messages.md') '[w1/b1] first note' -Encoding utf8

  # ---- first wait: shows the new message and regenerates the board ----
  $w1 = Invoke-Orch 'wait.ps1' -Ids 'b1,b2' -Timeout 0 -Root $repo
  Assert-Contains $w1 '-- recent messages:' 'first wait shows recent messages'
  Assert-Contains $w1 '[w1/b1] first note' 'first wait shows the new message'
  Assert-Contains $w1 'CHECK: pass' 'b1 check passes'
  Assert-Contains $w1 'CHECK: FAIL' 'b2 check fails'

  $board = Read-Board $repo
  Assert-Contains $board '# my board' 'hand-written heading survives the board run'
  Assert-Contains $board 'NOTE: keep this hand-written text' 'hand-written note survives the board run'
  Assert-True ((Count-Text $board '<!-- tasks:begin -->') -eq 1) 'board has exactly one begin marker'
  Assert-True ((Count-Text $board '<!-- tasks:end -->') -eq 1) 'board has exactly one end marker'
  Assert-True ($board.IndexOf('# my board') -lt $board.IndexOf('<!-- tasks:begin -->')) 'markers are appended below the hand-written text'

  $b1rows = @(Get-Content (Join-Path $repo '.orch/board.md') | Where-Object { $_ -match '^\|\s*b1\s*\|' })
  $b2rows = @(Get-Content (Join-Path $repo '.orch/board.md') | Where-Object { $_ -match '^\|\s*b2\s*\|' })
  Assert-True ($b1rows.Count -eq 1) "board has one row for b1 (got $($b1rows.Count))"
  Assert-True ($b2rows.Count -eq 1) "board has one row for b2 (got $($b2rows.Count))"
  Assert-Contains $b1rows[0] '| one.txt | done | pass | no |' 'b1 row has scope, state, check word and worktree=no'
  Assert-Contains $b2rows[0] '| two.txt | done | FAIL | no |' 'b2 row has scope, state, check word and worktree=no'
  Assert-True ((($b1rows[0] -split '\|').Count - 2) -eq 7) 'b1 row has seven cells'

  # ---- second wait: the same message is not repeated ----
  $w2 = Invoke-Orch 'wait.ps1' -Ids 'b1,b2' -Timeout 0 -Root $repo
  Assert-NotContains $w2 '[w1/b1] first note' 'second wait does not repeat an already shown message'
  Assert-NotContains $w2 '-- recent messages:' 'second wait prints no message section when nothing is new'
  Assert-True (Test-Path (Join-Path $repo '.orch/logs/messages.seen')) 'message line count is recorded in logs/messages.seen'

  # ---- a later message is shown, and text below the markers also survives a board run ----
  Add-Content (Join-Path $repo '.orch/board.md') 'AFTER: keep this too' -Encoding utf8
  Add-Content (Join-Path $repo '.orch/messages.md') '[w2/b2] second note' -Encoding utf8
  $null = Invoke-Orch 'board.ps1' -Root $repo
  $board2 = Read-Board $repo
  Assert-Contains $board2 '# my board' 'hand-written text above the markers still survives a direct board run'
  Assert-Contains $board2 'AFTER: keep this too' 'text below the end marker survives a board run'
  Assert-True ((Count-Text $board2 '<!-- tasks:begin -->') -eq 1) 'a second board run does not duplicate the begin marker'
  Assert-True ((Count-Text $board2 '<!-- tasks:end -->') -eq 1) 'a second board run does not duplicate the end marker'
  Assert-True (@(Get-Content (Join-Path $repo '.orch/board.md') | Where-Object { $_ -match '^\|\s*b1\s*\|' }).Count -eq 1) 'a second board run still has one row per task'

  $w3 = Invoke-Orch 'wait.ps1' -Ids 'b1,b2' -Timeout 0 -Root $repo
  Assert-Contains $w3 '[w2/b2] second note' 'a newly appended message is shown by the next wait'
  Assert-NotContains $w3 '[w1/b1] first note' 'the older message stays hidden after it was shown once'
} finally {
  Remove-TestRepos
}

Complete-Test 'wait.ps1 shows new messages once; board.ps1 regenerates the task table between markers'
