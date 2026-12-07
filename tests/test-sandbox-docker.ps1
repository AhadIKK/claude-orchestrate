# Sandbox with a REAL container engine: the mock worker runs inside mcr.microsoft.com/powershell (Linux), full
# dispatch -> wait -> verify; plus isolation probes (no host drive, -e NAME passes values, --network none is offline).
# Skips (passes) when docker is missing, its engine is not running, or it runs Windows containers.
# Runs on Windows PowerShell 5.1 and pwsh 7.
. "$PSScriptRoot/_lib/harness.ps1"
$dockerExe = (Get-Command docker -ErrorAction SilentlyContinue).Source
if (-not $dockerExe -and $env:LOCALAPPDATA) {
  $guess = Join-Path $env:LOCALAPPDATA 'Programs/DockerDesktop/resources/bin/docker.exe'
  if (Test-Path $guess) { $dockerExe = $guess; $env:Path = (Split-Path $guess) + [IO.Path]::PathSeparator + $env:Path }
}
$serverOs = $null
if ($dockerExe) { $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; $serverOs = & $dockerExe version --format '{{.Server.Os}}' 2>$null; $ErrorActionPreference = $eap }
if ("$serverOs".Trim() -ne 'linux') { Write-Host "  skip real docker sandbox (docker: $(if ($dockerExe) { "engine os '$serverOs'" } else { 'not found' }))"; Complete-Test 'real docker sandbox (skipped)' }
$eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
& $dockerExe pull -q mcr.microsoft.com/powershell:latest 2>&1 | Out-Null
$ErrorActionPreference = $eap
# the Linux image has pwsh only; the sandbox runs the agent by its bare name, so the agent must be pwsh
$pwshExe = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
if (-not $pwshExe) { Write-Host '  skip real docker sandbox (pwsh not installed)'; Complete-Test 'real docker sandbox (skipped)' }
# -EncodedCommand: Windows PowerShell 5.1 strips embedded double quotes from native arguments
function Enc([string]$c) { [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($c)) }
$lib = (Join-Path $script:RepoRoot 'tests/_lib').Replace('\', '/')
try {
  $dir = Join-Path ([IO.Path]::GetTempPath()) ('orch-cfg-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
  New-Item -ItemType Directory -Force $dir | Out-Null; [void]$script:TestDirs.Add($dir)
  function Set-Cfg([string]$net) {
    $cfg = [ordered]@{ stall_minutes = 1; dead_minutes = 3; verify_timeout_sec = 60
      sandbox = [ordered]@{ mode = 'docker'; engine = 'docker'; engine_args = @(); image = 'mcr.microsoft.com/powershell:latest'
        network = $net; mounts = @("${lib}:/mocklib:ro"); env = @('ORCH_SECRET_TEST') }
      agents = @{ mock = [ordered]@{ exe = $pwshExe; args = @('-NoProfile', '-File', '/mocklib/mock-worker.ps1')
          readonly_args = @('-NoProfile', '-File', '/mocklib/mock-worker.ps1', '--readonly'); model_flag = '--model'; prompt_flag = '-p'; model = ''; model_cheap = ''; fallback = '' } } }
    $cfg | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $dir 'cfg.json') -Encoding utf8
    $env:ORCH_USER_CONFIG = Join-Path $dir 'cfg.json'
  }
  Set-Cfg 'default'
  $env:ORCH_SECRET_TEST = 'hunter2-not-in-logs'

  Write-Host '-- 1 full flow in a real container'
  $r = New-TestRepo
  New-Brief $r 's1' @('Goal: write the scope file', 'Scope: src/s1.txt', 'Mock: ok', 'Done-when: `Test-Path src/s1.txt`')
  $out = Invoke-Orch dispatch.ps1 -Agent mock -Id s1 -Root $r
  Assert-Contains $out 'DISPATCHED mock s1' 'dispatched'
  $null = Wait-Until { Test-Path (Join-Path $r '.orch/results/s1.md') } 120
  $w = Invoke-Orch wait.ps1 -Root $r
  Write-Host $w
  Assert-Contains $w 'DONE' 'task DONE'
  Assert-Contains $w 'CHECK: pass' 'check passes on the host'
  Assert-Contains $w 'SCOPE: ok' 'scope ok'
  Assert-True (Test-Path (Join-Path $r 'src/s1.txt')) 'file written through the /work mount is on the host'
  $log = Get-Content (Join-Path $r '.orch/logs/s1.log') -Raw
  Assert-Contains $log '=== sandbox: docker' 'log shows the sandbox command'
  Assert-NotContains $log 'hunter2' 'secret value never appears in the log'
  Assert-True (-not (Test-Path (Join-Path $r '.orch/tasks/s1.sandbox.md')) -or ((Get-Content (Join-Path $r '.orch/tasks/s1.sandbox.md') -Raw) -notmatch [regex]::Escape($r))) 'sandbox brief has no host paths'

  Write-Host '-- 2 isolation probes (same mounts/flags the sandbox uses)'
  $probe = 'Write-Output ("user=" + (Test-Path /c/Users) + (Test-Path /mnt/c)); Write-Output ("secret=" + $env:ORCH_SECRET_TEST); Write-Output ("work=" + (Get-ChildItem /work -Name | Sort-Object) -join ",")'
  $ErrorActionPreference = 'Continue'; $p = & $dockerExe run --rm -v "$($r.Replace('\','/')):/work" -e ORCH_SECRET_TEST -w /work mcr.microsoft.com/powershell:latest pwsh -NoProfile -EncodedCommand (Enc $probe) 2>&1 | Out-String
  Write-Host $p
  Assert-Contains $p 'user=FalseFalse' 'host drive is not visible in the container'
  Assert-Contains $p 'secret=hunter2-not-in-logs' '-e NAME passes the value through'
  $n = & $dockerExe run --rm --network none mcr.microsoft.com/powershell:latest pwsh -NoProfile -EncodedCommand (Enc 'try { $null = [Net.Dns]::GetHostAddresses("github.com"); "net=yes" } catch { "net=no" }') 2>&1 | Out-String
  $ErrorActionPreference = 'Stop'
  Assert-Contains $n 'net=no' 'network none blocks the network'

  Write-Host '-- 3 network none through dispatch'
  Set-Cfg 'none'
  $r2 = New-TestRepo
  New-Brief $r2 's2' @('Goal: x', 'Scope: src/s2.txt', 'Mock: ok', 'Done-when: `Test-Path src/s2.txt`')
  $null = Invoke-Orch dispatch.ps1 -Agent mock -Id s2 -Root $r2
  $null = Wait-Until { Test-Path (Join-Path $r2 '.orch/results/s2.md') } 120
  $w2 = Invoke-Orch wait.ps1 -Root $r2
  Assert-Contains $w2 'CHECK: pass' 'offline sandbox task passes'
  Assert-Contains (Get-Content (Join-Path $r2 '.orch/logs/s2.log') -Raw) '--network none' 'log shows --network none'
} finally { Remove-TestRepos; Remove-Item Env:ORCH_SECRET_TEST -ErrorAction SilentlyContinue }
Complete-Test 'real docker sandbox'

