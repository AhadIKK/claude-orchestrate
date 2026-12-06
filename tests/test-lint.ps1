# Brief linter tests for dispatch.ps1 (warnings, -Strict refusal, no meta left behind).
# Runs on Windows PowerShell 5.1 and PowerShell 7.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/_lib/harness.ps1"

function Wait-MockDone([string]$repo, [string]$id) {
  $res = Join-Path $repo ".orch/results/$id.md"
  $null = Wait-Until { Test-Path $res } 30
  $mf = Join-Path $repo ".orch/logs/$id.meta.json"
  if (Test-Path $mf) {
    try {
      $m = Get-Content $mf -Raw | ConvertFrom-Json
      if ($m.pid) {
        $null = Wait-Until { -not (Get-Process -Id $m.pid -ErrorAction SilentlyContinue) } 30
      }
    } catch {}
  }
}

try {
  Use-MockAgent
  $repo = New-TestRepo

  # 1. Clean brief -> no warning, dispatches normally (and also passes -Strict)
  New-Brief $repo 'clean1' @(
    'Goal: create clean output file',
    'Scope: src/clean1.txt',
    'Done-when: `exit 0`',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'clean1' -Root $repo
  Assert-Contains $out 'DISPATCHED mock clean1' 'clean brief dispatches'
  Assert-NotContains $out 'WARNING:' 'clean brief gives no warning'
  Wait-MockDone $repo 'clean1'

  New-Brief $repo 'clean-strict' @(
    'Goal: create clean output file under -Strict',
    'Scope: src/clean-strict.txt',
    'Done-when: `Get-Date | Out-Null`',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'clean-strict' -Root $repo -Strict
  Assert-Contains $out 'DISPATCHED mock clean-strict' 'clean brief dispatches with -Strict'
  Assert-NotContains $out 'WARNING:' 'clean brief with single pipe gives no warning'
  Wait-MockDone $repo 'clean-strict'

  # 2. Clean read-only brief without Done-when -> no warning
  New-Brief $repo 'ro1' @(
    'Goal: inspect the repo',
    'Scope: read-only',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'ro1' -Root $repo -ReadOnly -Strict
  Assert-Contains $out 'DISPATCHED mock ro1' 'read-only brief without Done-when dispatches with -Strict'
  Assert-NotContains $out 'WARNING:' 'read-only brief without Done-when gives no warning'
  Wait-MockDone $repo 'ro1'

  # 3. 25 non-empty body lines + blank lines + Worker contract section (>25 total lines) -> no warning
  $body25 = @(
    'Goal: test exact 25-line body boundary',
    'Scope: src/b25.txt',
    'Done-when: `exit 0`',
    'Mock: ok',
    ''
  )
  for ($i = 6; $i -le 25; $i++) { $body25 += "Context line $i" }
  $body25 += @(
    '',
    '---',
    '## Worker contract (mandatory)',
    'Extra contract line 1',
    'Extra contract line 2',
    'Extra contract line 3'
  )
  New-Brief $repo 'edge25' $body25
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'edge25' -Root $repo -Strict
  Assert-Contains $out 'DISPATCHED mock edge25' '25 non-empty body lines passes -Strict'
  Assert-NotContains $out 'WARNING:' 'lines below Worker contract do not count toward 25-line limit'
  Wait-MockDone $repo 'edge25'

  # 4. Non-false-positive Scope filenames (foo..bar.txt, src/orch.txt) -> no warning
  New-Brief $repo 'edge-scope' @(
    'Goal: allow valid filenames containing dots or orch',
    'Scope: src/foo..bar.txt, src/orch.txt',
    'Done-when: `exit 0`',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'edge-scope' -Root $repo -Strict
  Assert-Contains $out 'DISPATCHED mock edge-scope' 'valid filenames with .. or orch pass -Strict'
  Assert-NotContains $out 'WARNING:' 'valid filenames with .. or orch give no warning'
  Wait-MockDone $repo 'edge-scope'

  # 5. Individual lint checks warn without blocking when -Strict is not passed
  New-Brief $repo 'bad-goal' @(
    'Scope: src/g.txt',
    'Done-when: `exit 0`',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'bad-goal' -Root $repo
  Assert-Contains $out 'WARNING: brief bad-goal:' 'missing Goal warns with brief id'
  Assert-Contains $out 'DISPATCHED mock bad-goal' 'missing Goal does not block without -Strict'
  Wait-MockDone $repo 'bad-goal'

  New-Brief $repo 'bad-dw' @(
    'Goal: missing done-when',
    'Scope: src/dw.txt',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'bad-dw' -Root $repo
  Assert-Contains $out 'WARNING: brief bad-dw:' 'missing Done-when warns for non-read-only task'
  Assert-Contains $out 'DISPATCHED mock bad-dw' 'missing Done-when does not block without -Strict'
  Wait-MockDone $repo 'bad-dw'

  New-Brief $repo 'bad-spans' @(
    'Goal: too many backticks',
    'Scope: src/sp.txt',
    'Done-when: `exit 0` and `src/sp.txt` exists',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'bad-spans' -Root $repo
  Assert-Contains $out 'WARNING: brief bad-spans:' 'multiple backticked spans in Done-when warns'
  Assert-Contains $out 'DISPATCHED mock bad-spans' 'multiple backticked spans does not block without -Strict'
  Wait-MockDone $repo 'bad-spans'

  New-Brief $repo 'bad-and' @(
    'Goal: && in check command',
    'Scope: src/and.txt',
    'Done-when: `echo a && echo b`',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'bad-and' -Root $repo
  Assert-Contains $out 'WARNING: brief bad-and:' '&& in check command warns'
  Assert-Contains $out 'DISPATCHED mock bad-and' '&& in check command does not block without -Strict'
  Wait-MockDone $repo 'bad-and'

  New-Brief $repo 'bad-or' @(
    'Goal: || in check command',
    'Scope: src/or.txt',
    'Done-when: `echo a || exit 1`',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'bad-or' -Root $repo
  Assert-Contains $out 'WARNING: brief bad-or:' '|| in check command warns'
  Assert-Contains $out 'DISPATCHED mock bad-or' '|| in check command does not block without -Strict'
  Wait-MockDone $repo 'bad-or'

  $body26 = @(
    'Goal: exceed 25 non-empty lines',
    'Scope: src/long.txt',
    'Done-when: `exit 0`',
    'Mock: ok'
  )
  for ($i = 6; $i -le 27; $i++) { $body26 += "Extra line $i" }
  New-Brief $repo 'bad-long' $body26
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'bad-long' -Root $repo
  Assert-Contains $out 'WARNING: brief bad-long:' 'body > 25 non-empty lines warns'
  Assert-Contains $out 'DISPATCHED mock bad-long' 'body > 25 non-empty lines does not block without -Strict'
  Wait-MockDone $repo 'bad-long'

  New-Brief $repo 'bad-abs' @(
    'Goal: absolute scope path',
    'Scope: /tmp/abs.txt',
    'Done-when: `exit 0`',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'bad-abs' -Root $repo
  Assert-Contains $out 'WARNING: brief bad-abs:' 'absolute Scope path warns'
  Assert-Contains $out 'DISPATCHED mock bad-abs' 'absolute Scope path does not block without -Strict'
  Wait-MockDone $repo 'bad-abs'

  New-Brief $repo 'bad-winabs' @(
    'Goal: Windows absolute scope path',
    'Scope: C:\temp\winabs.txt',
    'Done-when: `exit 0`',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'bad-winabs' -Root $repo
  Assert-Contains $out 'WARNING: brief bad-winabs:' 'Windows absolute Scope path warns'
  Assert-Contains $out 'DISPATCHED mock bad-winabs' 'Windows absolute Scope path does not block without -Strict'
  Wait-MockDone $repo 'bad-winabs'

  New-Brief $repo 'bad-dotdot' @(
    'Goal: parent traversal in scope',
    'Scope: src/../escape.txt',
    'Done-when: `exit 0`',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'bad-dotdot' -Root $repo
  Assert-Contains $out 'WARNING: brief bad-dotdot:' 'Scope with .. warns'
  Assert-Contains $out 'DISPATCHED mock bad-dotdot' 'Scope with .. does not block without -Strict'
  Wait-MockDone $repo 'bad-dotdot'

  New-Brief $repo 'bad-orch' @(
    'Goal: scope inside .orch',
    'Scope: .orch/board.md',
    'Done-when: `exit 0`',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'bad-orch' -Root $repo
  Assert-Contains $out 'WARNING: brief bad-orch:' 'Scope inside .orch/ warns'
  Assert-Contains $out 'DISPATCHED mock bad-orch' 'Scope inside .orch/ does not block without -Strict'
  Wait-MockDone $repo 'bad-orch'

  # 6. Existing "not a known command" warning is kept
  New-Brief $repo 'bad-cmd' @(
    'Goal: unknown check command',
    'Scope: src/cmd.txt',
    'Done-when: `definitelynotarealcommand123 --flag`',
    'Mock: ok'
  )
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'bad-cmd' -Root $repo
  # Windows PowerShell 5.1 wraps long warnings at the console width (CI runners), so match without whitespace
Assert-Contains ($out -replace '\s', '') 'notaknowncommand' 'existing unknown command warning is preserved'
  Assert-Contains $out 'DISPATCHED mock bad-cmd' 'unknown command warning does not block'
  Wait-MockDone $repo 'bad-cmd'

  # 7. -Strict refuses a bad brief and leaves no meta (or brief edits / tmp) behind
  New-Brief $repo 'strict-bad' @(
    'Scope: .orch/messages.md, ../oops.txt',
    'Done-when: `echo a && echo b` and `extra`'
  )
  $briefPath = Join-Path $repo '.orch/tasks/strict-bad.md'
  $beforeBrief = Get-Content $briefPath -Raw
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'strict-bad' -Root $repo -Strict
  $exitCode = $LASTEXITCODE
  Assert-True ($exitCode -ne 0) "-Strict exits non-zero on bad brief (got $exitCode)"
  Assert-NotContains $out 'DISPATCHED' '-Strict does not dispatch a bad brief'
  Assert-Contains $out 'WARNING: brief strict-bad:' '-Strict still reports lint warning(s)'
  Assert-True (-not (Test-Path (Join-Path $repo '.orch/logs/strict-bad.meta.json'))) '-Strict leaves no meta.json behind'
  Assert-True (-not (Test-Path (Join-Path $repo '.orch/tmp/strict-bad'))) '-Strict leaves no tmp dir behind'
  Assert-True ((Get-Content $briefPath -Raw) -eq $beforeBrief) '-Strict does not rewrite the brief'
} finally {
  Remove-TestRepos
}

Complete-Test 'test-lint'
