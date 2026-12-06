# Tests the Stop hook (session-stop.ps1) that enforces the HANDOFF.md update.
. "$PSScriptRoot/_lib/harness.ps1"
$hookScript = Join-Path $S 'session-stop.ps1'

# Runs the hook like Claude Code does: JSON on stdin, returns stdout.
function Invoke-Hook([hashtable]$payload, [hashtable]$envVars = @{}) {
  $json = $payload | ConvertTo-Json -Compress
  $old = @{}; foreach ($k in $envVars.Keys) { $old[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $envVars[$k]) }
  try { $out = $json | & $script:Shell -NoProfile -ExecutionPolicy Bypass -File $hookScript 2>&1 | ForEach-Object { "$_" } }
  finally { foreach ($k in $envVars.Keys) { [Environment]::SetEnvironmentVariable($k, $old[$k]) } }
  ($out -join "`n").Trim()
}
function Add-Event([string]$repo, [string]$ev, [datetime]$t) {
  Add-Content (Join-Path $repo '.orch/events.jsonl') (@{ ev = $ev; id = 'x'; t = $t.ToString('o') } | ConvertTo-Json -Compress) -Encoding utf8
}

try {
  $tmpTranscript = Join-Path ([IO.Path]::GetTempPath()) ("orch-transcript-" + [guid]::NewGuid().ToString('N') + '.jsonl')
  Set-Content $tmpTranscript '{}' -Encoding ascii
  [void]$script:TestDirs.Add($tmpTranscript)
  (Get-Item $tmpTranscript).CreationTime = (Get-Date).AddMinutes(-30)

  Write-Host '-- no .orch folder'
  $plain = Join-Path ([IO.Path]::GetTempPath()) ('orch-plain-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
  New-Item -ItemType Directory $plain | Out-Null; [void]$script:TestDirs.Add($plain)
  Assert-True ((Invoke-Hook @{ cwd = $plain }) -eq '') 'silent without .orch'

  Write-Host '-- events after the handoff in this session'
  $r = New-TestRepo
  Set-Content (Join-Path $r '.orch/HANDOFF.md') '# old handoff' -Encoding utf8
  (Get-Item (Join-Path $r '.orch/HANDOFF.md')).LastWriteTime = (Get-Date).AddMinutes(-20)
  Add-Event $r 'dispatch' (Get-Date).AddMinutes(-10)
  Add-Event $r 'verify' (Get-Date).AddMinutes(-5)
  $out = Invoke-Hook @{ cwd = $r; transcript_path = $tmpTranscript; stop_hook_active = $false }
  Assert-Contains $out '"decision":"block"' 'blocks when the handoff is stale'
  Assert-Contains $out '1 dispatch' 'reason counts the events'
  Assert-Contains $out 'HANDOFF.md' 'reason names the handoff file'

  Write-Host '-- loop guard and worker sessions'
  Assert-True ((Invoke-Hook @{ cwd = $r; transcript_path = $tmpTranscript; stop_hook_active = $true }) -eq '') 'silent on the second stop (stop_hook_active)'
  Assert-True ((Invoke-Hook @{ cwd = $r; transcript_path = $tmpTranscript } @{ ORCH_TASK_ID = 'w1' }) -eq '') 'silent inside a worker session'

  Write-Host '-- handoff rewritten after the events'
  Set-Content (Join-Path $r '.orch/HANDOFF.md') '# new handoff' -Encoding utf8
  Assert-True ((Invoke-Hook @{ cwd = $r; transcript_path = $tmpTranscript }) -eq '') 'silent once the handoff is newer than the events'

  Write-Host '-- events from an earlier session only'
  $r2 = New-TestRepo
  Add-Event $r2 'dispatch' (Get-Date).AddHours(-3)
  (Get-Item (Join-Path $r2 '.orch/events.jsonl')).LastWriteTime = (Get-Date).AddHours(-3)
  Assert-True ((Invoke-Hook @{ cwd = $r2; transcript_path = $tmpTranscript }) -eq '') 'silent when all events predate this session'

  Write-Host '-- broken input never traps the session'
  $out = 'not json' | & $script:Shell -NoProfile -ExecutionPolicy Bypass -File $hookScript 2>&1
  Assert-True ($LASTEXITCODE -eq 0) 'exit 0 on malformed stdin'
} finally { Remove-TestRepos }
Complete-Test 'Stop hook enforces HANDOFF.md only when this session changed orchestration state'
