# models.ps1: show and switch worker models in the user config (ORCH_USER_CONFIG), with a fake OpenCode (.cmd).
#  - show: current models with their source, free / Go / other lists; a configured model the account can't use is flagged
#  - -Use go refused without Go models; with them it writes the oc_go_models preset
#  - -Model refuses an id the account can't use, accepts one it can; other user keys are kept
#  - -Use free removes the oc_* keys (back to plugin defaults); -Agy sets the Antigravity tier
# Windows only (the fake OpenCode is a .cmd); passes elsewhere.
. "$PSScriptRoot/_lib/harness.ps1"
if ($env:OS -ne 'Windows_NT') { Write-Host '  skip (fake OpenCode is a .cmd)'; Complete-Test 'models.ps1 (skipped)' }
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('orch-mdl-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $tmp | Out-Null
[void]$script:TestDirs.Add($tmp)
$env:ORCH_PROJECTS = Join-Path $tmp 'projects.txt'   # model cache lives next to it
$cfgFile = Join-Path $tmp 'orchestrate.config.json'
$env:ORCH_USER_CONFIG = $cfgFile
function Set-FakeOc([string[]]$models) {
  $script:fake = Join-Path $tmp 'opencode.cmd'
  $lines = @('@echo off', 'if "%1"=="models" (') + @($models | ForEach-Object { "  echo $_" }) + @('  exit /b 0', ')', 'exit /b 0')
  Set-Content $script:fake $lines -Encoding ascii
  Remove-Item (Join-Path $tmp 'opencode-models.txt') -ErrorAction SilentlyContinue
}
function Read-Cfg { Get-Content $cfgFile -Raw | ConvertFrom-Json }
try {
  Write-Host '-- free-only account'
  Set-FakeOc @('opencode/hy4-flash-free', 'opencode/deepseek-v4.1-flash-free', 'opencode/big-pickle')
  ([ordered]@{ oc_exe = $script:fake; oc_model = 'opencode-go/glm-5.4'; stall_minutes = 7 } | ConvertTo-Json) | Set-Content $cfgFile -Encoding utf8
  $out = Invoke-Orch models.ps1
  Assert-Contains $out 'opencode-go/glm-5.4' 'shows the configured model'
  Assert-Contains $out 'not available to this account' 'flags a configured model the account cannot use'
  Assert-Contains $out '[your config]' 'marks values from the user config'
  Assert-Contains $out '[plugin default]' 'marks plugin defaults'
  Assert-Contains $out 'Free (no plan needed): 2' 'counts the free models'
  Assert-Contains $out 'not marked free (may be billed per use): 1' 'lists other Zen models apart from free ones'
  Assert-Contains $out 'Go plan (paid): none on this account' 'says there are no Go models'

  $out = Invoke-Orch models.ps1 -Use go
  Assert-Contains $out 'no OpenCode Go models' '-Use go refused without Go'
  Assert-True ((Read-Cfg).oc_model -eq 'opencode-go/glm-5.4') 'refused switch leaves the config alone'

  $out = Invoke-Orch models.ps1 -Model opencode-go/kimi-k3
  Assert-Contains $out 'Go models need the paid OpenCode Go plan' '-Model refuses a Go id without Go'

  $out = Invoke-Orch models.ps1 -Model opencode/hy4-flash-free -Agy flash
  Assert-Contains $out 'SET oc_model = opencode/hy4-flash-free' 'sets an available model'
  Assert-Contains $out 'SET agy_model = flash' 'sets the Antigravity tier'
  $c = Read-Cfg
  Assert-True ($c.oc_model -eq 'opencode/hy4-flash-free' -and $c.agy_model -eq 'flash') 'written to the user config'
  Assert-True ($c.stall_minutes -eq 7 -and $c.oc_exe -eq $script:fake) 'other keys in the user config are kept'

  $out = Invoke-Orch models.ps1 -Use free
  Assert-Contains $out 'SET oc_model = (plugin default)' '-Use free resets to the plugin default'
  $c = Read-Cfg
  Assert-True (-not $c.PSObject.Properties['oc_model'] -and $c.stall_minutes -eq 7) '-Use free removes oc_model and keeps the rest'
  Assert-Contains $out 'opencode/deepseek-v4.1-flash-free' 'now shows the free default'

  Write-Host '-- Go account'
  Set-FakeOc @('opencode/hy4-flash-free', 'opencode-go/deepseek-v4.1-flash', 'opencode-go/hy4-flash', 'opencode-go/glm-5.4')
  $out = Invoke-Orch models.ps1 -Use go
  Assert-Contains $out 'SET oc_model = opencode-go/deepseek-v4.1-flash' '-Use go sets the Go model'
  Assert-Contains $out 'SET oc_fallback = opencode-go/hy4-flash' '-Use go sets the cheapest Go model as fallback'
  $c = Read-Cfg
  Assert-True ($c.oc_model_cheap -eq 'opencode-go/hy4-flash') 'Go cheap model written'
  Assert-Contains $out 'Go plan (paid): 3' 'lists the Go models'

  Write-Host '-- -Test'
  # fake: "run -m <id> <prompt>"; good-fast answers at once, good-slow after a moment, broken errors, hang never answers
  $fake2 = Join-Path $tmp 'opencode2.cmd'
  Set-Content $fake2 @(
    '@echo off',
    'if "%1"=="models" (',
    '  echo opencode/good-slow-free',
    '  echo opencode/good-fast-free',
    '  echo opencode/broken-free',
    '  echo opencode-go/paid',
    '  exit /b 0',
    ')',
    'if "%3"=="opencode/good-fast-free" ( echo PONG & exit /b 0 )',
    'if "%3"=="opencode/good-slow-free" ( ping -n 3 127.0.0.1 >nul & echo PONG & exit /b 0 )',
    'if "%3"=="opencode/broken-free" ( echo Error: Upstream request failed: Model is unavailable. & exit /b 1 )',
    'exit /b 0') -Encoding ascii
  Remove-Item (Join-Path $tmp 'opencode-models.txt') -ErrorAction SilentlyContinue
  $c = Read-Cfg; $c | Add-Member oc_exe $fake2 -Force; ($c | ConvertTo-Json -Depth 5) | Set-Content $cfgFile -Encoding utf8
  $out = Invoke-Orch models.ps1 -Test
  Assert-Contains $out 'Testing 3 model(s)' 'tests only the free models'
  Assert-Contains $out 'Working (2 of 3)' 'counts the working models'
  Assert-True ($out.IndexOf('opencode/good-fast-free') -lt $out.IndexOf('opencode/good-slow-free')) 'fastest first'
  Assert-Contains $out 'Model is unavailable' 'shows why a model failed'
  Assert-NotContains $out 'opencode-go/paid' 'paid models are not tested'
  Assert-True (-not (Read-Cfg).PSObject.Properties['oc_free_models']) 'without -Save nothing is written'
  $out = Invoke-Orch models.ps1 -Test -Save
  Assert-Contains $out 'SET oc_free_models' '-Save reports the new order'
  Assert-True (((Read-Cfg).oc_free_models -join ',') -eq 'opencode/good-fast-free,opencode/good-slow-free') "-Save writes the working models, fastest first (got $((Read-Cfg).oc_free_models -join ','))"
  $out = Invoke-Orch models.ps1 -Test -Only opencode/broken-free
  Assert-Contains $out 'Testing 1 model(s)' '-Only limits the test'
} finally { Remove-TestRepos }
Complete-Test 'models.ps1 shows and switches worker models'
