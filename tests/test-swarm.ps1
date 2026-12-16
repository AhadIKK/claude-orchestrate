# swarm.ps1 and the brief Agent:/Model: lines, with two mock workers (mock, mock2).
#  - -Plan: each task's agent and model from its brief; nothing dispatched
#  - overlapping scopes in one batch refused before anything starts (allowed when one Depends-on the other)
#  - unknown agent refused; an OpenCode model the account can't use refused (Windows: fake OpenCode .cmd)
#  - a real swarm: three tasks on two workers and three models finish; a Depends-on task is queued, then released
#  - dispatch -Id alone uses the brief's Agent:/Model:; -Model given wins over the brief
#  - free OpenCode tasks without a Model: line are spread over oc_free_models, -PerModel per model
. "$PSScriptRoot/_lib/harness.ps1"
function Get-TestMeta([string]$repo, [string]$id) {
  $f = Join-Path $repo ".orch/logs/$id.meta.json"
  if (Test-Path $f) { Get-Content $f -Raw | ConvertFrom-Json }
}
function Add-Mock2 {
  $c = Get-Content $env:ORCH_USER_CONFIG -Raw | ConvertFrom-Json
  $c.agents | Add-Member mock2 ($c.agents.mock | ConvertTo-Json -Depth 5 | ConvertFrom-Json) -Force
  ($c | ConvertTo-Json -Depth 8) | Set-Content $env:ORCH_USER_CONFIG -Encoding utf8
}
try {
  Use-MockAgent -Model 'm-default'; Add-Mock2
  $repo = New-TestRepo
  New-Brief $repo 'a1' @('Goal: a', 'Agent: mock', 'Model: m-alpha', 'Scope: a.txt', 'Done-when: `exit 0`')
  New-Brief $repo 'b1' @('Goal: b', 'Agent: mock2', 'Model: cheap', 'Scope: b.txt', 'Done-when: `exit 0`')
  New-Brief $repo 'c1' @('Goal: c', '**Agent:** mock2', 'Scope: c.txt', 'Done-when: `exit 0`')
  New-Brief $repo 'd1' @('Goal: d', 'Agent: mock', 'Model: m-delta', 'Scope: a.txt', 'Depends-on: a1', 'Done-when: `exit 0`')

  Write-Host '-- plan'
  $out = Invoke-Orch swarm.ps1 -Root $repo -Plan
  Assert-Contains $out 'PLAN OK: 4 task(s)' 'plan ok (d1 overlaps a1 but depends on it)'
  Assert-True ($out -match '(?m)^a1\s+mock\s+m-alpha') 'a1: mock on m-alpha' $out
  Assert-True ($out -match '(?m)^b1\s+mock2\s+cheap') 'b1: mock2, cheap' $out
  Assert-True ($out -match '(?m)^c1\s+mock2\s+m-default \(default\)') 'c1: mock2 (bold Agent: line), default model' $out
  Assert-True (-not (Test-Path (Join-Path $repo '.orch/logs/a1.meta.json'))) '-Plan dispatches nothing'

  Write-Host '-- refusals'
  New-Brief $repo 'e1' @('Goal: e', 'Agent: mock', 'Scope: a.txt, e.txt', 'Done-when: `exit 0`')
  New-Brief $repo 'f1' @('Goal: f', 'Agent: nosuch', 'Scope: f.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch swarm.ps1 -Root $repo -Id 'a1,e1,f1'
  Assert-Contains $out 'NOT STARTED' 'problems stop the swarm'
  Assert-Contains $out 'a1 and e1 both edit a.txt' 'overlap in the batch'
  Assert-Contains $out "unknown agent 'nosuch'" 'unknown agent'
  Assert-True (-not (Test-Path (Join-Path $repo '.orch/logs/a1.meta.json'))) 'nothing started when refused'
  Remove-Item (Join-Path $repo '.orch/tasks/e1.md'), (Join-Path $repo '.orch/tasks/f1.md')

  Write-Host '-- swarm'
  $out = Invoke-Orch swarm.ps1 -Root $repo
  Assert-Contains $out 'SWARM: 4 of 4' 'all four started or queued'
  Assert-True ($out -match 'DISPATCHED mock a1 m-alpha') 'a1 dispatched on mock m-alpha' $out
  Assert-True ($out -match 'DISPATCHED mock2 b1 m-default') 'b1 dispatched on mock2, cheap model' $out
  Assert-Contains $out 'QUEUED d1 waiting for: a1' 'd1 queued behind a1'
  $out = Invoke-Orch wait.ps1 -Root $repo -Timeout 120
  foreach ($i in 'a1', 'b1', 'c1', 'd1') { Assert-True (Test-Path (Join-Path $repo ".orch/results/$i.md")) "$i finished" $out }
  Assert-True ((Get-TestMeta $repo 'd1').model -eq 'm-delta') 'released d1 kept its brief model'
  Assert-True ((Get-TestMeta $repo 'c1').agent -eq 'mock2') 'c1 ran on mock2'

  Write-Host '-- dispatch reads the brief'
  New-Brief $repo 'g1' @('Goal: g', 'Agent: mock2', 'Model: m-gamma', 'Scope: g.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch dispatch.ps1 -Id g1 -Root $repo
  Assert-True ($out -match 'DISPATCHED mock2 g1 m-gamma') 'dispatch -Id uses Agent:/Model:' $out
  New-Brief $repo 'h1' @('Goal: h', 'Agent: mock', 'Model: m-hotel', 'Scope: h.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch dispatch.ps1 -Id h1 -Root $repo -Model m-override
  Assert-True ($out -match 'DISPATCHED mock h1 m-override') '-Model wins over the brief' $out
  New-Brief $repo 'i1' @('Goal: i', 'Scope: i.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch dispatch.ps1 -Id i1 -Root $repo
  Assert-Contains $out "add an 'Agent: oc'" 'no -Agent and no Agent: line is refused'
  [void](Invoke-Orch wait.ps1 -Root $repo -Timeout 60)

  if ($env:OS -eq 'Windows_NT') {
    Write-Host '-- OpenCode: spread over free models, unusable model refused'
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('orch-swarm-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force $tmp | Out-Null; [void]$script:TestDirs.Add($tmp)
    $env:ORCH_PROJECTS = Join-Path $tmp 'projects.txt'
    $fake = Join-Path $tmp 'opencode.cmd'
    Set-Content $fake @('@echo off', 'if "%1"=="models" (', '  echo opencode/f1-free', '  echo opencode/f2-free', '  echo opencode/f3-free', '  exit /b 0', ')', 'exit /b 0') -Encoding ascii
    $c = Get-Content $env:ORCH_USER_CONFIG -Raw | ConvertFrom-Json
    $c | Add-Member oc_exe $fake -Force; $c | Add-Member oc_model 'opencode/f1-free' -Force
    $c | Add-Member oc_free_models @('opencode/f2-free', 'opencode/gone-free', 'opencode/f3-free') -Force
    ($c | ConvertTo-Json -Depth 8) | Set-Content $env:ORCH_USER_CONFIG -Encoding utf8
    $r2 = New-TestRepo
    foreach ($n in 1..5) { New-Brief $r2 "o$n" @("Goal: o$n", 'Agent: oc', "Scope: o$n.txt", 'Done-when: `exit 0`') }
    $out = Invoke-Orch swarm.ps1 -Root $r2 -Plan -PerModel 2
    Assert-True (([regex]::Matches($out, 'opencode/f1-free')).Count -eq 2) 'two tasks on the default model' $out
    Assert-True (([regex]::Matches($out, 'opencode/f2-free \(spread\)')).Count -eq 2) 'next two on the next free model' $out
    Assert-True (([regex]::Matches($out, 'opencode/f3-free \(spread\)')).Count -eq 1) 'last one on the third' $out
    Assert-NotContains $out 'gone-free' 'a free model the account lacks is not used'
    New-Brief $r2 'o6' @('Goal: o6', 'Agent: oc', 'Model: opencode-go/paid', 'Scope: o6.txt', 'Done-when: `exit 0`')
    $out = Invoke-Orch swarm.ps1 -Root $r2 -Id o6 -Plan
    Assert-Contains $out "model 'opencode-go/paid' is not available" 'unusable designated model refused'
  }
} finally { Remove-TestRepos }
Complete-Test 'swarm.ps1'
