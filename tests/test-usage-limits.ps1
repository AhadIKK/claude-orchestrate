# OpenCode allowance rules, with a fake OpenCode (.cmd) and a fake Go price list.
#  - a model that stops cleanly without a result: no other model is tried; the task ends blocked with its reason
#  - a Go usage-limit error: the limit is recorded, the other Go models are skipped, the free last resort runs
#  - the next dispatch skips Go while the limit is active and runs on a free model
#  - a task on a free model never falls back to a paid one; an expensive Go fallback is dropped
#  - usage.ps1 lists worker usage and the active limit
# Windows only (the fake OpenCode is a .cmd); passes elsewhere.
. "$PSScriptRoot/_lib/harness.ps1"
if ($env:OS -ne 'Windows_NT') { Write-Host '  skip (fake OpenCode is a .cmd)'; Complete-Test 'usage limits (skipped)' }
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('orch-lim-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $tmp | Out-Null; [void]$script:TestDirs.Add($tmp)
$env:ORCH_PROJECTS = Join-Path $tmp 'projects.txt'
$env:ORCH_GO_CATALOG_OFFLINE = '1'
$fake = Join-Path $tmp 'opencode.cmd'
# %7 is the model: run --standalone --auto --format json -m <model> <prompt>
$stop = '{"type":"step_finish","timestamp":1,"part":{"type":"step-finish","reason":"stop","tokens":{"input":10,"output":5,"reasoning":0,"cache":{"read":0}}}}'
Set-Content $fake @(
  '@echo off',
  'if "%1"=="models" (',
  '  echo opencode-go/cheap-go', '  echo opencode-go/pricey-go', '  echo opencode/a-free', '  echo opencode/b-free',
  '  exit /b 0', ')',
  'if "%2"=="--help" ( echo   --standalone --auto --format --agent --model & exit /b 0 )',
  'if "%7"=="opencode-go/cheap-go" (',
  '  echo {"type":"error","error":{"type":"provider.go-limit","message":"OpenCode Go 5 hour usage limit reached.","retryAfterMs":7200000}}',
  '  exit /b 1', ')',
  '  echo {"type":"text","part":{"type":"text","text":"I cannot do this from here."}}',
  "  echo $stop",
  'exit /b 0') -Encoding ascii
# fake price list (cache file, kept fresh): cheap-go 0.1/1M in, pricey-go 5/1M in, both $60 monthly
$cat = @{ data = @(
    @{ id = 'cheap-go'; type = 'chat'; cost = @{ text = @{ input = @{ price = 0.1; cache = @{ read = 0.01 } }; output = @{ price = 0.4 } } }; go = @{ monthly_usage = @{ go = 60 } } },
    @{ id = 'pricey-go'; type = 'chat'; cost = @{ text = @{ input = @{ price = 5; cache = @{ read = 0.5 } }; output = @{ price = 20 } } }; go = @{ monthly_usage = @{ go = 60 } } }) }
($cat | ConvertTo-Json -Depth 10) | Set-Content (Join-Path $tmp 'go-models.json') -Encoding utf8
function Set-Oc([string]$model, $fallback) {
  Use-MockAgent -Settings @{ oc_exe = $fake; oc_model = $model; oc_model_cheap = $model; oc_fallback = $fallback
    oc_free_models = @('opencode/a-free', 'opencode/b-free'); oc_go_last_resort = 'opencode/b-free' }
}
function Read-Log([string]$repo, [string]$id) { $p = Join-Path $repo ".orch/logs/$id.log"; if (Test-Path $p) { [IO.File]::ReadAllText($p) } else { '' } }
function Wait-Result([string]$repo, [string]$id) { [void](Wait-Until { Test-Path (Join-Path $repo ".orch/results/$id.md") } 60); Start-Sleep -Milliseconds 800 }
try {
  $repo = New-TestRepo
  Write-Host '-- clean stop: no fallback'
  Set-Oc 'opencode/a-free' 'opencode/b-free'
  New-Brief $repo 'u1' @('Goal: x', 'Scope: u1.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch dispatch.ps1 -Agent oc -Id u1 -Root $repo
  Assert-Contains $out 'DISPATCHED oc u1 opencode/a-free' 'dispatched on the free model'
  Wait-Result $repo 'u1'
  $res = Get-Content (Join-Path $repo '.orch/results/u1.md') -Raw
  Assert-Contains $res 'STATUS: blocked' 'clean stop ends blocked'
  Assert-Contains $res 'I cannot do this from here.' 'the reason is kept'
  Assert-NotContains (Read-Log $repo 'u1') 'retrying on opencode/b-free' 'no second model after a clean stop'

  Write-Host '-- free task never falls back to paid'
  Set-Oc 'opencode/a-free' 'opencode-go/cheap-go'
  New-Brief $repo 'u2' @('Goal: x', 'Scope: u2.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch dispatch.ps1 -Agent oc -Id u2 -Root $repo
  Assert-Contains ($out -replace '\s+', ' ') 'not falling back to paid opencode-go/cheap-go' 'paid fallback dropped'
  Assert-Contains $out 'fallback=opencode/b-free' 'next free model is the fallback'
  Wait-Result $repo 'u2'

  Write-Host '-- expensive Go fallback dropped'
  Set-Oc 'opencode-go/cheap-go' 'opencode-go/pricey-go'
  New-Brief $repo 'u3' @('Goal: x', 'Scope: u3.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch dispatch.ps1 -Agent oc -Id u3 -Root $repo
  Assert-Contains ($out -replace '\s+', ' ') "Not using 'opencode-go/pricey-go' as fallback" 'expensive fallback dropped'
  Assert-Contains $out 'fallback=opencode/b-free' 'free last resort added'

  Write-Host '-- Go limit: recorded, Go skipped, free last resort runs'
  Wait-Result $repo 'u3'
  $log = Read-Log $repo 'u3'
  Assert-Contains $log 'retrying on opencode/b-free' 'went on to the free last resort'
  $lim = Get-Content (Join-Path $tmp 'limits.json') -Raw | ConvertFrom-Json
  Assert-True ([bool]$lim.'opencode-go') 'Go limit recorded' (Get-Content (Join-Path $tmp 'limits.json') -Raw)
  Assert-Contains (Get-Content (Join-Path $repo '.orch/results/u3.md') -Raw) 'STATUS: blocked' 'ends blocked, not dead (no retry)'

  Write-Host '-- next dispatch avoids Go while limited'
  New-Brief $repo 'u4' @('Goal: x', 'Scope: u4.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch dispatch.ps1 -Agent oc -Id u4 -Root $repo
  Assert-Contains ($out -replace '\s+', ' ') "usage limit for 'opencode-go/cheap-go' is used up" 'warns about the limit'
  Assert-Contains $out 'DISPATCHED oc u4 opencode/b-free' 'runs on a free model'
  Wait-Result $repo 'u4'

  Write-Host '-- usage.ps1'
  $out = Invoke-Orch usage.ps1 -Hours 5
  Assert-Contains $out 'OpenCode Go (every paid Go model)' 'shows the active Go limit'

  Write-Host '-- read-only lint'
  New-Brief $repo 'u5' @('Goal: x', 'Scope: read-only', 'Done-when: `exit 0`')
  $out = Invoke-Orch dispatch.ps1 -Agent mock -Id u5 -Root $repo -ReadOnly
  Assert-Contains ($out -replace '\s+', ' ') 'read-only task has a Done-when check' 'warns on a read-only check'
  [void](Invoke-Orch wait.ps1 -Root $repo -Timeout 60)
} finally { Remove-Item Env:ORCH_GO_CATALOG_OFFLINE -ErrorAction SilentlyContinue; Remove-TestRepos }
Complete-Test 'usage limits'
