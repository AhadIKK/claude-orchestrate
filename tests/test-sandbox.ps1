# Sandbox (container) mode for CLI workers, using tests/_lib/fake-docker.ps1 as the engine (no Docker needed).
# Runs on Windows PowerShell 5.1 and pwsh 7.
#  1 config mode docker + fake engine -> engine argv has the mounts, -w /work, -e NAME (no value), image;
#    a rewritten <id>.sandbox.md brief; the mock ran in the work dir and its result landed
#  2 ORCH_SANDBOX=off overrides the config -> runs on the host, engine not called
#  3 config mode off + ORCH_SANDBOX=podman -> sandboxed
#  4 missing engine -> clear error in the log, no result, wait reports DEAD
#  5 doctor reports the sandbox line ([ok] with the fake engine, [!!] when missing, [--] when off)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/_lib/harness.ps1"
$fake = Join-Path $PSScriptRoot '_lib/fake-docker.ps1'

function Use-Sandbox([string]$Mode, [string]$Engine = '', [string[]]$EngineArgs = @(), [string[]]$Mounts = @(), [string[]]$EnvNames = @()) {
  # oc/agy point nowhere so doctor.ps1 never calls a real OpenCode or Antigravity (they can be slow or busy)
  $none = Join-Path ([IO.Path]::GetTempPath()) 'orch-sb-none'
  Use-MockAgent -Settings @{ sandbox = [ordered]@{ mode = $Mode; engine = $Engine; engine_args = @($EngineArgs)
      image = 'orch-test-image:1'; mounts = @($Mounts); env = @($EnvNames) }
    oc_exe = "$none/opencode-cli.exe"; agy_ls = "$none/ls.exe"; agy_app = "$none/app.exe"; agy_daemon_dir = "$none/daemon" }
}
function Use-FakeSandbox([string]$Mode, [string[]]$Mounts = @(), [string[]]$EnvNames = @()) {
  Use-Sandbox $Mode $script:Shell @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $fake) $Mounts $EnvNames
}
function Wait-Result([string]$Repo, [string]$Id, [int]$Seconds = 60) {
  $res = Join-Path $Repo ".orch/results/$Id.md"
  $null = Wait-Until { (Test-Path $res) -and ((Get-Content $res -Raw) -match '(?m)^SUMMARY:') } $Seconds
  Test-Path $res
}
function Norm([string]$p) { $p.Replace('\', '/').TrimEnd('/').ToLower() }

$fakeLog = Join-Path ([IO.Path]::GetTempPath()) ('orch-fakedocker-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
$env:FAKE_DOCKER_LOG = $fakeLog
try {
  # ---- 1. sandboxed run through the fake engine ----
  $extra = Join-Path ([IO.Path]::GetTempPath()) 'orch-sb-extra'
  $env:ORCH_SB_TEST_SECRET = 'sekrit-do-not-log-42'
  Use-FakeSandbox 'docker' @("${extra}:/data:ro") @('ORCH_SB_TEST_SECRET')
  $repo = New-TestRepo
  New-Brief $repo 'sb1' @('Mock: ok', 'Scope: src/a.txt', 'Done-when: `exit 0`')
  $out = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'sb1' -Root $repo
  Assert-Contains $out 'DISPATCHED mock sb1' '1: dispatch prints DISPATCHED'
  Assert-True (Wait-Result $repo 'sb1') '1: result landed in .orch/results/sb1.md' (Get-Content (Join-Path $repo '.orch/logs/sb1.log') -Raw -ErrorAction SilentlyContinue)
  Assert-True (Test-Path $fakeLog) '1: the engine was called'
  $argv = @(Get-Content $fakeLog -ErrorAction SilentlyContinue)
  $joined = $argv -join ' '
  Assert-True ($argv[0] -eq 'run' -and $argv -contains '--rm' -and $argv -contains '-i') '1: run --rm -i' $joined
  $ni = [array]::IndexOf($argv, '--network'); Assert-True ($ni -ge 0 -and $argv[$ni + 1] -eq 'default') '1: --network default' $joined
  $vols = @(for ($k = 0; $k -lt $argv.Count - 1; $k++) { if ($argv[$k] -eq '-v') { $argv[$k + 1] } })
  Assert-True (@($vols | Where-Object { (Norm $_) -eq ((Norm $repo) + ':/work') }).Count -eq 1) '1: -v <workdir>:/work' ($vols -join ' | ')
  Assert-True (@($vols | Where-Object { (Norm $_) -eq ((Norm $repo) + '/.orch:/orch') }).Count -eq 1) '1: -v <orch>:/orch' ($vols -join ' | ')
  Assert-True ($vols -contains "${extra}:/data:ro") '1: extra mount passed as -v' ($vols -join ' | ')
  $wi = [array]::IndexOf($argv, '-w'); Assert-True ($wi -ge 0 -and $argv[$wi + 1] -eq '/work') '1: -w /work' $joined
  $ei = [array]::IndexOf($argv, 'ORCH_SB_TEST_SECRET'); Assert-True ($ei -gt 0 -and $argv[$ei - 1] -eq '-e') '1: -e NAME for configured env' $joined
  Assert-NotContains $joined 'sekrit-do-not-log-42' '1: env value never on the engine command line'
  $log = Get-Content (Join-Path $repo '.orch/logs/sb1.log') -Raw
  Assert-NotContains $log 'sekrit-do-not-log-42' '1: env value never in the log'
  Assert-Contains $log '=== sandbox:' '1: log records the sandbox command'
  $ii = [array]::IndexOf($argv, 'orch-test-image:1'); Assert-True ($ii -gt $wi) '1: image follows the options' $joined
  Assert-True ($ii -ge 0 -and $argv[$ii + 1] -in 'pwsh', 'powershell') '1: agent command is the bare exe name' $joined
  Assert-Contains $joined '/orch/tasks/sb1.sandbox.md' '1: prompt points at /orch/tasks/<id>.sandbox.md'
  $sbBrief = Join-Path $repo '.orch/tasks/sb1.sandbox.md'
  Assert-True (Test-Path $sbBrief) '1: sandbox brief written'
  $sbText = Get-Content $sbBrief -Raw
  Assert-Contains $sbText 'Work directory: `/work`' '1: sandbox brief maps the work directory to /work'
  Assert-Contains $sbText '/orch/results/sb1.md' '1: sandbox brief maps the orch folder to /orch'
  Assert-NotContains $sbText.ToLower() ($repo.Replace('\', '/').ToLower()) '1: no host path (forward slashes) left in the sandbox brief'
  Assert-NotContains $sbText.ToLower() ($repo.Replace('/', '\').ToLower()) '1: no host path (back slashes) left in the sandbox brief'
  Assert-True ((Get-Content (Join-Path $repo 'src/a.txt') -Raw -ErrorAction SilentlyContinue) -match 'mock') '1: mock ran in the mounted work dir'
  Assert-Contains $log 'fake-docker: image=orch-test-image:1' '1: engine output in the worker log'
  Assert-True (-not (Test-Path (Join-Path $repo '.orch/results/sb1.sandbox.md'))) '1: no stray sandbox result file'
  $w = Invoke-Orch 'wait.ps1' -Ids 'sb1' -Timeout 0 -Root $repo
  Assert-Contains $w 'DONE' '1: wait shows DONE'

  # ---- 2. ORCH_SANDBOX=off wins over the config ----
  Remove-Item $fakeLog -Force -ErrorAction SilentlyContinue
  $env:ORCH_SANDBOX = 'off'
  $repo = New-TestRepo
  New-Brief $repo 'sb2' @('Mock: ok', 'Scope: src/b.txt', 'Done-when: `exit 0`')
  $null = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'sb2' -Root $repo
  Assert-True (Wait-Result $repo 'sb2') '2: host run wrote its result'
  Assert-True (-not (Test-Path $fakeLog)) '2: engine not called when ORCH_SANDBOX=off'
  Assert-True (-not (Test-Path (Join-Path $repo '.orch/tasks/sb2.sandbox.md'))) '2: no sandbox brief on the host path'

  # ---- 3. config off, ORCH_SANDBOX=podman turns it on ----
  Remove-Item $fakeLog -Force -ErrorAction SilentlyContinue
  $env:ORCH_SANDBOX = 'podman'
  Use-FakeSandbox 'off'
  $repo = New-TestRepo
  New-Brief $repo 'sb3' @('Mock: ok', 'Scope: src/c.txt', 'Done-when: `exit 0`')
  $null = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'sb3' -Root $repo
  Assert-True (Wait-Result $repo 'sb3') '3: sandboxed run wrote its result'
  Assert-True (Test-Path $fakeLog) '3: engine called when ORCH_SANDBOX overrides mode off'
  Remove-Item Env:ORCH_SANDBOX -ErrorAction SilentlyContinue

  # ---- 4. engine missing -> clear failure, no result, DEAD ----
  Use-Sandbox 'docker' 'orch-no-such-engine'
  $repo = New-TestRepo
  New-Brief $repo 'sb4' @('Mock: ok', 'Scope: src/d.txt', 'Done-when: `exit 0`')
  $null = Invoke-Orch 'dispatch.ps1' -Agent mock -Id 'sb4' -Root $repo
  $log4 = Join-Path $repo '.orch/logs/sb4.log'
  $null = Wait-Until { (Test-Path $log4) -and ((Get-Content $log4 -Raw) -match 'not found') } 60
  $l4 = Get-Content $log4 -Raw -ErrorAction SilentlyContinue
  Assert-Contains "$l4" "sandbox engine 'orch-no-such-engine' not found" '4: clear engine-missing error in the log'
  $meta = Get-Content (Join-Path $repo '.orch/logs/sb4.meta.json') -Raw | ConvertFrom-Json
  $null = Wait-Until { -not (Get-Process -Id $meta.pid -ErrorAction SilentlyContinue) } 30
  Assert-True (-not (Test-Path (Join-Path $repo '.orch/results/sb4.md'))) '4: no result written'
  $w = Invoke-Orch 'wait.ps1' -Ids 'sb4' -Timeout 0 -Root $repo
  Assert-Contains $w 'DEAD' '4: wait reports DEAD'

  # ---- 5. doctor sandbox line ----
  $d = Invoke-Orch 'doctor.ps1' -Root $repo
  Assert-Contains $d "[!!] sandbox mode 'docker' but engine 'orch-no-such-engine' not found" '5: doctor warns when the engine is missing'
  Use-FakeSandbox 'docker'
  $d = Invoke-Orch 'doctor.ps1' -Root $repo
  Assert-Contains $d "[ok] sandbox mode 'docker'" '5: doctor ok with the engine found'
  Use-Sandbox 'off' 'orch-no-such-engine'
  $d = Invoke-Orch 'doctor.ps1' -Root $repo
  Assert-Contains $d '[--] sandbox off' '5: doctor shows sandbox off'
}
finally {
  Remove-Item Env:ORCH_SANDBOX, Env:FAKE_DOCKER_LOG, Env:ORCH_SB_TEST_SECRET -ErrorAction SilentlyContinue
  Remove-Item $fakeLog -Force -ErrorAction SilentlyContinue
  Remove-TestRepos
}
Complete-Test 'test-sandbox'
