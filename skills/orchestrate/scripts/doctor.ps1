<#
Preflight check: is everything installed, signed in and configured? Run before the first orchestration.
  -Deep   also send a tiny test task to Antigravity's configured model (uses a little quota)
#>
param([string]$Root = (Get-Location).Path, [switch]$Deep)
. "$PSScriptRoot/lib.ps1"
$cfg = Get-OrchConfig
$Root = (Resolve-Path $Root).Path
$bad = 0
function Ok($m) { "[ok] $m" }
function Warn($m) { "[!!] $m" }
function Fail($m) { "[XX] $m"; $script:bad++ }

"orchestrate doctor - $Root"
if ($PSVersionTable.PSVersion.Major -ge 5) { Ok "PowerShell $($PSVersionTable.PSVersion)" } else { Fail 'PowerShell 5.1+ required' }
$userCfg = Join-Path $HOME '.claude/orchestrate.config.json'
if (Test-Path $userCfg) { try { $null = Get-Content $userCfg -Raw | ConvertFrom-Json; Ok "user config $userCfg" } catch { Fail "user config is not valid JSON: $userCfg" } }
else { Warn "no user config ($userCfg); using defaults (agent default models)" }

# --- git ---
if (Test-GitRepo $Root) {
  Ok 'git repository'
  $head = git -C $Root rev-parse --verify HEAD 2>$null
  if (-not $head) { Warn 'no commits yet: -Worktree mode needs at least one commit' }
  $dirty = @(git -C $Root status --porcelain 2>$null | Where-Object { $_ -notmatch '\.orch/' })
  if ($dirty.Count) { Warn "$($dirty.Count) uncommitted change(s): commit before a run so worker changes are easy to review/revert" } else { Ok 'working tree clean' }
  $null = git -C $Root check-ignore -q .orch/x 2>$null
  if ($LASTEXITCODE -eq 0) { Ok '.orch/ is git-ignored' } else { Warn '.orch/ is not in .gitignore (add it)' }
} else { Warn 'not a git repository: run "git init" and commit, so every worker change can be diffed and reverted' }

# --- OpenCode ---
$oc = X $cfg.oc_exe
if (-not ($oc -and (Test-Path $oc))) { $oc = (Get-Command opencode-cli, opencode -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
if ($oc) {
  Ok "OpenCode CLI: $oc"
  $models = @(Invoke-OcModelsList $oc | Where-Object { $_ -match '^\S+/\S+$' })   # not a pipe: see lib.ps1
  if (-not $models.Count) { Fail 'OpenCode returned no models: sign in to a provider (opencode auth login)' }
  else {
    Ok "OpenCode: $($models.Count) models available"
    foreach ($k in 'oc_model', 'oc_model_cheap', 'oc_fallback') {
      $v = $cfg.$k
      if (-not $v) { continue }
      if ($models -contains $v) { Ok "$k = $v" } else { Fail ("$k = $v is not in 'opencode models'" + $(if ($v -like 'opencode-go/*') { ' (Go models need the paid OpenCode Go plan; free ones are opencode/*-free)' } else { '' }) + '; dispatch will use a free model instead') }
    }
    if (-not $cfg.oc_model) { Warn 'oc_model is empty: OpenCode will use its own default model' }
    $rf = @(Get-OcRunFlags $oc)
    $missing = @('--standalone', '--auto', '--format', '--agent' | Where-Object { $rf.Count -and $rf -notcontains $_ })
    if ($missing.Count) { Warn "this OpenCode's 'run' lacks $($missing -join ', ') (older version): workers still run without them; update OpenCode for the full feature set" }
  }
} else { Fail 'OpenCode CLI not found (install OpenCode, or set oc_exe)' }

# --- Antigravity ---
$ls = X $cfg.agy_ls
$wrap = Get-ChildItem (X '~/.gemini/antigravity/bin') -Filter 'agentapi*' -ErrorAction SilentlyContinue | Select-Object -First 1
if ((Test-Path $ls) -or $wrap) { Ok 'Antigravity agentapi found' } else { Fail 'Antigravity not found (install it, open it once, sign in; or set agy_ls)' }
try { $null = Connect-Agy $cfg -NoStart; Ok 'Antigravity is running' }
catch { if (Test-Path (X $cfg.agy_app)) { Warn 'Antigravity is not running (dispatch starts it automatically)' } else { Warn 'Antigravity is not running and agy_app was not found: start it manually' } }
Ok "agy_model = $($cfg.agy_model), agy_model_cheap = $($cfg.agy_model_cheap)"
if ($Deep) {
  try {
    $c = Connect-Agy $cfg
    $o = & $c.Exe @($c.Pre) new-conversation "--model=$($cfg.agy_model)" '--title=orch-doctor' 'Reply OK' 2>&1 | Out-String
    if ($o -match 'conversationId') { Ok "Antigravity accepted model '$($cfg.agy_model)'" }
    elseif ($o -match 'no available model') { Fail "Antigravity has no model '$($cfg.agy_model)' (dispatch will fall back to the pro/flash tier)" }
    else { Fail "Antigravity test failed: $($o.Trim())" }
  } catch { Fail "Antigravity test failed: $($_.Exception.Message)" }
}

# --- optional CLI workers ---
foreach ($a in $cfg.agents.PSObject.Properties) {
  $e = Find-Exe @($a.Value.exe)
  if ($e) { Ok "optional worker '$($a.Name)': $e" } else { "[--] optional worker '$($a.Name)' not installed" }
}

# --- optional container sandbox for CLI workers ---
$sb = $cfg.sandbox
$sbMode = if ($env:ORCH_SANDBOX) { $env:ORCH_SANDBOX } elseif ($sb -and $sb.mode) { [string]$sb.mode } else { 'off' }
$sbMode = $sbMode.Trim().ToLower()
$sbEngine = if ($sb -and $sb.engine) { [string]$sb.engine } else { 'docker' }
if ($sbMode -in 'docker', 'podman' -and $sbEngine -in 'docker', 'podman') { $sbEngine = $sbMode }
$sbFound = Find-Exe @($sbEngine)
if ($sbMode -in 'off', 'false', 'no', '0', 'none', '') { "[--] sandbox off (engine '$sbEngine' $(if ($sbFound) { 'found' } else { 'not found' }))" }
elseif (-not $sbFound) { Warn "sandbox mode '$sbMode' but engine '$sbEngine' not found: CLI workers will fail (install it or ORCH_SANDBOX=off)" }
elseif (-not ($sb -and $sb.image)) { Warn "sandbox mode '$sbMode', engine '$sbEngine' found, but sandbox.image is not set" }
else { Ok "sandbox mode '$sbMode': engine '$sbEngine' found ($sbFound), image $($sb.image)" }

if ($bad) { "`n$bad problem(s) found." } else { "`nAll required checks passed." }
