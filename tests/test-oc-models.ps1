# OpenCode model guard: dispatch only runs models the account can use (`opencode models`).
#  - Resolve-OcModels drops unavailable ids, keeps available ones in order, substitutes a free model when none is
#    left (oc_free_models order first), and changes nothing when the list can't be read
#  - Get-OcModels caches the list for an hour
#  - dispatch -Agent oc -Model opencode-go/... on an account without Go: warns and runs a free model (Windows: the
#    fake OpenCode is a .cmd)
# Runs on Windows PowerShell 5.1 and pwsh 7.
. "$PSScriptRoot/_lib/harness.ps1"
. (Join-Path $S 'lib.ps1')
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('orch-ocm-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $tmp | Out-Null
[void]$script:TestDirs.Add($tmp)
$env:ORCH_PROJECTS = Join-Path $tmp 'projects.txt'   # the model cache lives next to it
try {
  Write-Host '-- Resolve-OcModels'
  $avail = @('opencode/hy4-flash-free', 'opencode/deepseek-v4.1-flash-free', 'anthropic/claude-x')
  $cfg = [pscustomobject]@{ oc_free_models = @('opencode/retired-free', 'opencode/deepseek-v4.1-flash-free') }
  $r = Resolve-OcModels @('opencode-go/kimi-k3', 'opencode/hy4-flash-free') $avail $cfg
  Assert-True (($r.Models -join ',') -eq 'opencode/hy4-flash-free') "unavailable Go model dropped, available fallback kept (got $($r.Models -join ','))"
  Assert-True (($r.Dropped -join ',') -eq 'opencode-go/kimi-k3') 'dropped list names the Go model'
  Assert-True (-not $r.Substitute) 'no substitute needed when one model is left'

  $r = Resolve-OcModels @('opencode-go/kimi-k3', 'opencode-go/glm-5.4') $avail $cfg
  Assert-True ($r.Substitute -eq 'opencode/deepseek-v4.1-flash-free') "substitute follows oc_free_models, skipping unavailable ones (got $($r.Substitute))"
  Assert-True (($r.Models -join ',') -eq 'opencode/deepseek-v4.1-flash-free') 'substitute is the only model'

  $r = Resolve-OcModels @('opencode-go/kimi-k3') $avail ([pscustomobject]@{ oc_free_models = @() })
  Assert-True ($r.Substitute -eq 'opencode/hy4-flash-free') "without oc_free_models, any opencode/*-free is used (got $($r.Substitute))"

  $r = Resolve-OcModels @('anthropic/claude-x', 'opencode/hy4-flash-free') $avail $cfg
  Assert-True (($r.Models -join ',') -eq 'anthropic/claude-x,opencode/hy4-flash-free') 'available models keep their order'

  $r = Resolve-OcModels @('opencode-go/kimi-k3') @() $cfg
  Assert-True (($r.Models -join ',') -eq 'opencode-go/kimi-k3' -and -not $r.Dropped.Count) 'unreadable model list changes nothing'

  if ($env:OS -ne 'Windows_NT') { Write-Host '  skip dispatch part (fake OpenCode is a .cmd)'; Complete-Test 'OpenCode model guard' }

  Write-Host '-- Get-OcModels cache'
  $fake = Join-Path $tmp 'opencode.cmd'
  $count = Join-Path $tmp 'calls.txt'
  Set-Content $fake @(
    '@echo off',
    "echo %* >> `"$count`"",
    'if "%1"=="models" (',
    '  echo opencode/hy4-flash-free',
    '  echo opencode/deepseek-v4.1-flash-free',
    '  exit /b 0',
    ')',
    'exit /b 0') -Encoding ascii
  $m1 = @(Get-OcModels $fake)
  $m2 = @(Get-OcModels $fake)
  Assert-True ($m1.Count -eq 2 -and $m1[0] -eq 'opencode/hy4-flash-free') "reads the model list (got $($m1 -join ','))"
  Assert-True (($m2 -join ',') -eq ($m1 -join ',')) 'second read returns the same list'
  Assert-True (@(Get-Content $count).Count -eq 1) 'second read comes from the cache (CLI called once)'

  Write-Host '-- a server left behind by opencode does not hold the caller''s output open'
  $spawner = Join-Path $tmp 'spawner.cmd'
  Set-Content $spawner @('@echo off', 'if "%1"=="models" (', '  start "" /b powershell -NoProfile -Command "Start-Sleep 25"', '  echo opencode/x-free', '  exit /b 0', ')', 'exit /b 0') -Encoding ascii
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $o = & $script:Shell -NoProfile -Command ". '$(Join-Path $S 'lib.ps1')'; Invoke-OcModelsList '$spawner'" 2>&1 | Out-String
  $sw.Stop()
  Assert-True ($o.Trim() -eq 'opencode/x-free') "reads the output (got '$($o.Trim())')"
  Assert-True ($sw.Elapsed.TotalSeconds -lt 15) "returns while the leftover process still runs (took $([int]$sw.Elapsed.TotalSeconds)s, the leftover lives 25s)"

  Write-Host '-- dispatch with a Go model on an account without Go'
  Use-MockAgent -Settings @{ oc_exe = $fake; oc_model = 'opencode-go/deepseek-v4.1-flash'; oc_model_cheap = 'opencode-go/qwen3.8-flash'
    oc_fallback = 'opencode-go/glm-5.4'; oc_free_models = @('opencode/deepseek-v4.1-flash-free', 'opencode/hy4-flash-free') }
  $repo = New-TestRepo
  New-Brief $repo 'g1' @('Goal: x', 'Scope: a.txt')
  $out = Invoke-Orch dispatch.ps1 -Agent oc -Id g1 -Root $repo
  Assert-Contains $out "OpenCode model 'opencode-go/deepseek-v4.1-flash' is not available" 'warns about the configured Go model'
  Assert-Contains $out "OpenCode model 'opencode-go/glm-5.4' is not available" 'warns about the Go fallback'
  Assert-Contains $out "Using the free model 'opencode/deepseek-v4.1-flash-free'" 'says which free model it uses'
  Assert-Contains $out 'DISPATCHED oc g1 opencode/deepseek-v4.1-flash-free' 'worker starts on the free model'
  $job = Get-Content (Join-Path $repo '.orch/logs/g1.job.json') -Raw | ConvertFrom-Json
  Assert-True (@($job.models | Where-Object { $_ -notmatch '^opencode/.+-free$' }).Count -eq 0 -and @($job.models)[0] -eq 'opencode/deepseek-v4.1-flash-free') "worker gets only free models, deepseek first (got $(@($job.models) -join ','))"

  New-Brief $repo 'g2' @('Goal: x', 'Scope: b.txt')
  $out = Invoke-Orch dispatch.ps1 -Agent oc -Id g2 -Root $repo -Model opencode/hy4-flash-free
  Assert-NotContains $out "'opencode/hy4-flash-free' is not available" 'an available model passes without a warning'
  Assert-NotContains $out 'Using the free model' 'no substitution when the asked model is available'
  Assert-Contains $out 'DISPATCHED oc g2 opencode/hy4-flash-free' 'available model is used as asked'
  $null = Invoke-Orch cancel.ps1 -Id g1 -Root $repo
  $null = Invoke-Orch cancel.ps1 -Id g2 -Root $repo

  Write-Host '-- older OpenCode without --standalone (npm 1.19)'
  function Set-FakeHelp([string[]]$helpFlags) {
    $lines = @(
      '@echo off',
      'if "%1"=="models" (',
      '  echo opencode/hy4-flash-free',
      '  echo opencode/deepseek-v4.1-flash-free',
      '  exit /b 0',
      ')',
      'if "%2"=="--help" (',
      '  echo opencode run [message..]',
      '  echo Options:') + @($helpFlags | ForEach-Object { "  echo       $_  some description" }) + @(
      '  exit /b 0',
      ')',
      'exit /b 0')
    Set-Content $fake $lines -Encoding ascii
    Remove-Item (Join-Path $tmp 'opencode-run-flags.txt') -ErrorAction SilentlyContinue
  }
  Set-FakeHelp @('--model', '--auto', '--format', '--agent')
  New-Brief $repo 'o1' @('Goal: x', 'Scope: c.txt')
  $out = Invoke-Orch dispatch.ps1 -Agent oc -Id o1 -Root $repo -Model opencode/hy4-flash-free
  Assert-Contains $out "doesn't support --standalone" 'warns that --standalone is unsupported'
  Assert-Contains $out 'DISPATCHED oc o1' 'still dispatches'
  $job = Get-Content (Join-Path $repo '.orch/logs/o1.job.json') -Raw | ConvertFrom-Json
  $a = @($job.args)
  Assert-True ($a -notcontains '--standalone') "worker runs without --standalone (args: $($a -join ' '))"
  Assert-True (($a -join ' ') -eq 'run --auto --format json') "other options kept in order (got: $($a -join ' '))"
  Assert-True (Test-Path (Join-Path $tmp 'opencode-run-flags.txt')) 'supported options are cached'

  Set-FakeHelp @('--model')
  New-Brief $repo 'o2' @('Goal: x', 'Scope: d.txt')
  $out = Invoke-Orch dispatch.ps1 -Agent oc -Id o2 -Root $repo -Model opencode/hy4-flash-free -ReadOnly
  $job = Get-Content (Join-Path $repo '.orch/logs/o2.job.json') -Raw | ConvertFrom-Json
  Assert-True ((@($job.args) -join ' ') -eq 'run') "unsupported options and their values dropped (got: $(@($job.args) -join ' '))"
  Assert-Contains $out "doesn't support --agent" 'warns that read-only is not enforced'

  Write-Host '-- current OpenCode keeps every option'
  Set-FakeHelp @('--model', '--standalone', '--auto', '--format', '--agent')
  New-Brief $repo 'o3' @('Goal: x', 'Scope: e.txt')
  $out = Invoke-Orch dispatch.ps1 -Agent oc -Id o3 -Root $repo -Model opencode/hy4-flash-free
  Assert-NotContains $out "doesn't support" 'no warning when every option is supported'
  $job = Get-Content (Join-Path $repo '.orch/logs/o3.job.json') -Raw | ConvertFrom-Json
  Assert-True ((@($job.args) -join ' ') -eq 'run --standalone --auto --format json') "all options kept (got: $(@($job.args) -join ' '))"
  foreach ($id in 'o1', 'o2', 'o3') { $null = Invoke-Orch cancel.ps1 -Id $id -Root $repo }
} finally { Remove-TestRepos }
Complete-Test 'OpenCode model guard'
