# route.ps1 / kind.ps1 / verify.ps1 history:
#  1. verify.ps1 appends one well-formed JSON line per verification to ORCH_HISTORY (folder created)
#  2. a broken history path never breaks verify
#  3. Get-TaskKind: Kind: line, read-only, tests, ui, docs, other
#  4. route.ps1 picks the best agent from a synthetic history; reports no-history; -Brief infers the kind
# Runs on Windows PowerShell 5.1 and pwsh 7. No real agents.
. "$PSScriptRoot/_lib/harness.ps1"
. (Join-Path $S 'kind.ps1')

$histDir = Join-Path ([IO.Path]::GetTempPath()) ('orch-hist-' + [guid]::NewGuid().ToString('N').Substring(0, 10))
[void]$script:TestDirs.Add($histDir)
$prevHist = $env:ORCH_HISTORY
try {
  # ---------------- 1. verify appends a history line ----------------
  $env:ORCH_HISTORY = Join-Path $histDir 'sub/history.jsonl'   # folder does not exist yet
  Use-MockAgent
  $repo = New-TestRepo
  $orch = Join-Path $repo '.orch'
  foreach ($d in 'results', 'logs') { New-Item -ItemType Directory -Force (Join-Path $orch $d) | Out-Null }
  New-Brief $repo 'h1' @('Goal: x', 'Scope: tests/test-a.ps1, tests/b.ps1', 'Done-when: `exit 0`')
  $meta = [ordered]@{ id = 'h1'; agent = 'oc'; model = 'm-1'; started = (Get-Date).AddMinutes(-4).ToString('o')
    workdir = $repo; worktree = $false; readonly = $false; scope = @('tests/test-a.ps1', 'tests/b.ps1'); check_cmd = 'exit 0' }
  $meta | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $orch 'logs/h1.meta.json') -Encoding utf8
  Set-Content (Join-Path $orch 'results/h1.md') @('STATUS: done', 'SUMMARY: s', 'FILES: none', 'VERIFY: none', 'NOTES: none') -Encoding utf8
  $out = Invoke-Orch 'verify.ps1' -Id h1 -Root $repo
  Assert-Contains $out 'CHECK: pass' 'verify: check passes'
  Assert-True (Test-Path $env:ORCH_HISTORY) 'verify: history file (and folder) created'
  $hl = @(Get-Content $env:ORCH_HISTORY | Where-Object { $_.Trim() })
  Assert-True ($hl.Count -eq 1) 'verify: exactly one history line' "($($hl.Count))"
  $r = $hl[0] | ConvertFrom-Json
  Assert-True ($r.project -eq (Split-Path $repo -Leaf)) 'history: project = repo folder name' "($($r.project))"
  Assert-True ($r.id -eq 'h1' -and $r.agent -eq 'oc' -and $r.model -eq 'm-1') 'history: id/agent/model'
  Assert-True ($r.kind -eq 'tests') 'history: kind inferred from scope snapshot' "($($r.kind))"
  Assert-True ($r.check -eq 'pass' -and $r.scope -eq 'ok') 'history: check=pass scope=ok' "($($r.check)/$($r.scope))"
  Assert-True ($r.readonly -eq $false) 'history: readonly false'
  Assert-True ($null -ne $r.minutes -and [double]$r.minutes -ge 3 -and [double]$r.minutes -le 6) 'history: minutes dispatch->result' "($($r.minutes))"
  Assert-True ($null -ne $r.t -and "$($r.t)" -ne '') 'history: timestamp'
  foreach ($k in 't', 'project', 'id', 'agent', 'model', 'kind', 'check', 'scope', 'minutes', 'readonly') {
    Assert-True ($r.PSObject.Properties.Name -contains $k) "history: has field $k"
  }

  # failing check + second verification -> second line, check=fail
  $meta.check_cmd = 'exit 3'
  $meta | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $orch 'logs/h1.meta.json') -Encoding utf8
  $out = Invoke-Orch 'verify.ps1' -Id h1 -Root $repo
  $hl = @(Get-Content $env:ORCH_HISTORY | Where-Object { $_.Trim() })
  Assert-True ($hl.Count -eq 2 -and ($hl[1] | ConvertFrom-Json).check -eq 'fail') 'verify: failing check appends check=fail'

  # ---------------- 2. broken history path never breaks verify ----------------
  $blocker = Join-Path $histDir 'blocker'
  Set-Content $blocker 'x' -Encoding ascii
  $env:ORCH_HISTORY = Join-Path $blocker 'nested/history.jsonl'   # parent is a file -> cannot create
  $out = Invoke-Orch 'verify.ps1' -Id h1 -Root $repo -NoRun
  Assert-Contains $out 'SCOPE: ok' 'verify: unwritable history does not break verify'
  Assert-True (Test-Path (Join-Path $orch 'results/h1.check')) 'verify: .check still written'

  # ---------------- 3. kind inference ----------------
  $kb = Join-Path $repo '.orch/tasks'
  function Get-K([string[]]$lines, [bool]$ro = $false) {
    $p = Join-Path $kb 'k.md'; Set-Content $p (@('# k') + $lines) -Encoding utf8; Get-TaskKind $p $null $ro
  }
  Assert-True ((Get-K @('Kind: backend', 'Scope: src/a.css')) -eq 'backend') 'kind: Kind: line wins'
  Assert-True ((Get-K @('**Kind:** Review', 'Scope: src/a.py')) -eq 'review') 'kind: bold/capitalised Kind: line'
  Assert-True ((Get-K @('Kind: banana', 'Scope: a.md')) -eq 'docs') 'kind: unknown Kind: falls back to inference'
  Assert-True ((Get-K @('Scope: read-only')) -eq 'research') 'kind: read-only scope -> research'
  Assert-True ((Get-K @('Scope: src/a.py') $true) -eq 'research') 'kind: readonly flag -> research'
  Assert-True ((Get-K @('Scope: tests/a.ps1, spec/b.js, lib/foo_test.go')) -eq 'tests') 'kind: all test paths -> tests'
  Assert-True ((Get-K @('Scope: tests/a.ps1, src/b.py')) -eq 'other') 'kind: mixed tests+src -> not tests'
  Assert-True ((Get-K @('Scope: web/a.tsx, web/b.css, src/c.py')) -eq 'ui') 'kind: mostly ui files -> ui'
  Assert-True ((Get-K @('Scope: web/a.tsx, src/c.py')) -eq 'other') 'kind: half ui -> not ui'
  Assert-True ((Get-K @('Scope: README.md, docs/x.txt, src/a.py')) -eq 'docs') 'kind: mostly md/txt -> docs'
  Assert-True ((Get-K @('Scope: src/a.py, src/b.ps1')) -eq 'other') 'kind: otherwise -> other'
  Assert-True ((Get-K @('Goal: no scope line')) -eq 'other') 'kind: no scope -> other'
  Assert-True ((Get-TaskKind (Join-Path $kb 'k.md') @('a.vue', 'b.svelte')) -eq 'ui') 'kind: scope snapshot overrides brief'

  # ---------------- 4. route.ps1 ----------------
  $env:ORCH_HISTORY = Join-Path $histDir 'route.jsonl'
  $recs = New-Object System.Collections.ArrayList
  function Add-R($id, $agent, $model, $kind, $check, $min, $proj = 'p1') {
    [void]$recs.Add(([ordered]@{ t = (Get-Date).ToString('o'); project = $proj; id = $id; agent = $agent; model = $model; kind = $kind
      check = $check; scope = 'ok'; minutes = $min; readonly = $false } | ConvertTo-Json -Compress))
  }
  # tests: oc/m1 3/4 pass (75%), agy/pro 3/3 pass (100%, slow), codex/c 3/3 pass faster but only 2 checked + 1 none
  Add-R 'a1' 'oc' 'm1' 'tests' 'pass' 5;  Add-R 'a2' 'oc' 'm1' 'tests' 'pass' 5
  Add-R 'a3' 'oc' 'm1' 'tests' 'fail' 5;  Add-R 'a4' 'oc' 'm1' 'tests' 'pass' 5
  Add-R 'b1' 'agy' 'pro' 'tests' 'pass' 20; Add-R 'b2' 'agy' 'pro' 'tests' 'pass' 20
  Add-R 'b3' 'agy' 'pro' 'tests' 'fail' 20
  Add-R 'b3' 'agy' 'pro' 'tests' 'pass' 22   # re-verification of b3 -> latest wins (pass)
  Add-R 'c1' 'codex' 'c' 'tests' 'pass' 1; Add-R 'c2' 'codex' 'c' 'tests' 'pass' 1; Add-R 'c3' 'codex' 'c' 'tests' 'none' 1
  # ui: tie on pass rate -> faster wins
  Add-R 'u1' 'agy' 'flash' 'ui' 'pass' 10; Add-R 'u2' 'agy' 'flash' 'ui' 'pass' 10; Add-R 'u3' 'agy' 'flash' 'ui' 'pass' 10
  Add-R 'u1' 'oc' 'm1' 'ui' 'pass' 4 'p2'; Add-R 'u2' 'oc' 'm1' 'ui' 'pass' 4 'p2'; Add-R 'u3' 'oc' 'm1' 'ui' 'pass' 4 'p2'
  # docs: only 2 runs -> not enough
  Add-R 'd1' 'oc' 'm1' 'docs' 'pass' 2; Add-R 'd2' 'oc' 'm1' 'docs' 'pass' 2
  [IO.File]::WriteAllLines($env:ORCH_HISTORY, [string[]]@($recs + 'not json {' + ''))

  $out = Invoke-Orch 'route.ps1' -Kind tests
  Assert-Contains $out 'ROUTE: agy -Model pro  (pass 100%, n=3, avg 20.7 min)' 'route: best pass rate wins, re-verify dedup'
  Assert-Contains $out 'oc' 'route: table lists other agents'
  Assert-Contains $out '75%' 'route: table shows pass %'
  $out = Invoke-Orch 'route.ps1' -Kind ui
  Assert-Contains $out 'ROUTE: oc -Model m1  (pass 100%, n=3, avg 4 min)' 'route: tie on pass rate -> fewer minutes'
  $out = Invoke-Orch 'route.ps1' -Kind docs
  Assert-Contains $out 'ROUTE: no history for docs; use references/routing.md' 'route: < 3 runs -> no history'
  $out = Invoke-Orch 'route.ps1' -Kind refactor
  Assert-Contains $out 'ROUTE: no history for refactor; use references/routing.md' 'route: unseen kind -> no history'
  New-Brief $repo 'rb' @('Goal: g', 'Scope: tests/x.ps1')
  $out = Invoke-Orch 'route.ps1' -Brief rb -Root $repo
  Assert-Contains $out 'ROUTE: agy -Model pro' 'route: -Brief infers kind tests'
  $env:ORCH_HISTORY = Join-Path $histDir 'missing.jsonl'
  $out = Invoke-Orch 'route.ps1' -Kind tests
  Assert-Contains $out 'ROUTE: no history for tests; use references/routing.md' 'route: missing history file -> no history'
} finally {
  $env:ORCH_HISTORY = $prevHist
  Remove-TestRepos
}
Complete-Test 'route.ps1 / kind.ps1 / verify history'
