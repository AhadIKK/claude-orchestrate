# Antigravity liveness: a brief IDLE between steps is not death; IDLE must last agy_idle_dead_minutes with no new
# steps. And a retry stops the previous worker first, so two workers never edit the same files.
. "$PSScriptRoot/_lib/harness.ps1"
try {
  Write-Host '-- Antigravity IDLE handling (fake agent API)'
  $r = New-TestRepo
  $orch = Join-Path $r '.orch'
  New-Item -ItemType Directory -Force (Join-Path $orch 'logs'), (Join-Path $orch 'results') | Out-Null
  New-Brief $r 'g1' @('Goal: x', 'Scope: a.txt')
  ([ordered]@{ id = 'g1'; agent = 'agy'; model = 'pro'; started = (Get-Date).AddMinutes(-10).ToString('o'); conv = 'conv-g1'; pid = $null; port_base = 20000 } |
    ConvertTo-Json) | Set-Content (Join-Path $orch 'logs/g1.meta.json') -Encoding utf8

  . (Join-Path $S 'lib.ps1')
  $cfg = Get-OrchConfig
  # fake Antigravity: status and step count are controlled by the test
  $script:FakeStatus = 'CASCADE_RUN_STATUS_IDLE'; $script:FakeSteps = 12
  function Connect-Agy { [pscustomobject]@{ Exe = 'fake'; Pre = @() } }
  function Invoke-AgyRpc($conn, [string]$method, [hashtable]$body) { [pscustomobject]@{ status = $script:FakeStatus; numTotalSteps = $script:FakeSteps } }
  $sf = Join-Path $orch 'logs/g1.agystate.json'

  $st = Get-TaskState $orch 'g1' $cfg
  Assert-True ($st.State -eq 'running') "first IDLE reading is not dead (got $($st.State))"
  $agyState = Get-Content $sf -Raw | ConvertFrom-Json
  Assert-True ([bool]$agyState.idle_since) 'IDLE start is recorded'

  $agyState.idle_since = (Get-Date).AddMinutes(-1).ToString('o'); $agyState | ConvertTo-Json | Set-Content $sf -Encoding utf8
  Assert-True ((Get-TaskState $orch 'g1' $cfg).State -eq 'running') 'IDLE for 1 minute is still running'

  $script:FakeStatus = 'CASCADE_RUN_STATUS_RUNNING'
  $null = Get-TaskState $orch 'g1' $cfg
  Assert-True (-not (Get-Content $sf -Raw | ConvertFrom-Json).idle_since) 'RUNNING clears the IDLE start'

  $script:FakeStatus = 'CASCADE_RUN_STATUS_IDLE'
  $null = Get-TaskState $orch 'g1' $cfg
  $agyState = Get-Content $sf -Raw | ConvertFrom-Json
  $agyState.idle_since = (Get-Date).AddMinutes(-4).ToString('o'); $agyState | ConvertTo-Json | Set-Content $sf -Encoding utf8
  Assert-True ((Get-TaskState $orch 'g1' $cfg).State -eq 'dead') 'IDLE for 4 minutes with no new steps is dead'

  $script:FakeSteps = 13
  Assert-True ((Get-TaskState $orch 'g1' $cfg).State -eq 'running') 'a new step revives it (IDLE start reset)'

  $agyState = Get-Content $sf -Raw | ConvertFrom-Json
  $agyState.idle_since = (Get-Date).AddMinutes(-4).ToString('o'); $agyState | ConvertTo-Json | Set-Content $sf -Encoding utf8
  Set-Content (Join-Path $orch 'results/g1.md') "STATUS: done`nSUMMARY: x" -Encoding utf8
  Assert-True ((Get-TaskState $orch 'g1' $cfg).State -eq 'done') 'a complete result wins over IDLE'

  Write-Host '-- retry stops the previous worker'
  Use-MockAgent
  $r2 = New-TestRepo
  New-Brief $r2 'h1' @('Goal: x', 'Scope: h.txt', 'Mock: hang', 'Done-when: `exit 0`')
  $out = Invoke-Orch dispatch.ps1 -Agent mock -Id h1 -Root $r2
  Assert-Contains $out 'DISPATCHED mock h1' 'hanging worker dispatched'
  $oldPid = (Get-Content (Join-Path $r2 '.orch/logs/h1.meta.json') -Raw | ConvertFrom-Json).pid
  Assert-True ([bool](Get-Process -Id $oldPid -ErrorAction SilentlyContinue)) 'first worker alive'
  (Get-Content (Join-Path $r2 '.orch/tasks/h1.md') -Raw).Replace('Mock: hang', 'Mock: ok') | Set-Content (Join-Path $r2 '.orch/tasks/h1.md') -Encoding utf8
  $out = Invoke-Orch dispatch.ps1 -Agent mock -Id h1 -Root $r2 -Force -Retry
  Assert-Contains $out 'DISPATCHED mock h1' 'retry dispatched'   # output: shown on failure
  $gone = Wait-Until { -not (Get-Process -Id $oldPid -ErrorAction SilentlyContinue) } 15
  Assert-True ([bool]$gone) 'previous worker was stopped by the retry'
  $newPid = (Get-Content (Join-Path $r2 '.orch/logs/h1.meta.json') -Raw | ConvertFrom-Json).pid
  Assert-True ($newPid -ne $oldPid) 'retry runs a new worker'
  $done = Wait-Until { Test-Path (Join-Path $r2 '.orch/results/h1.md') } 60
  Assert-True ([bool]$done) 'retried worker finished' ((Get-Content (Join-Path $r2 '.orch/logs/h1.log') -ErrorAction SilentlyContinue) -join ' | ')
} finally {
  foreach ($m in Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'orch-test-*' -Directory -ErrorAction SilentlyContinue) { }
  Remove-TestRepos
}
Complete-Test 'Antigravity liveness and retry safety'
