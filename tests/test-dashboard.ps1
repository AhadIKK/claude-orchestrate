# End-to-end tests for skills/orchestrate/scripts/dashboard.ps1 and commands/dashboard.md.
# Runs on Windows PowerShell 5.1 and pwsh 7; uses the mock worker, no real agents.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/_lib/harness.ps1"

function Wait-Result([string]$Repo, [string]$Id, [int]$Seconds = 60) {
  $res = Join-Path $Repo ".orch/results/$Id.md"
  $null = Wait-Until {
    if (-not (Test-Path $res)) { return $false }
    $text = Get-Content $res -Raw -ErrorAction SilentlyContinue
    [bool](($text -match '(?m)^STATUS:') -and ($text -match '(?m)^SUMMARY:'))
  } $Seconds
  Test-Path $res
}

try {
  Use-MockAgent
  $repo = New-TestRepo

  # 1. Dispatch two mock tasks: one ok (pass) and one badscope.
  New-Brief $repo 't-pass' @('Mock: ok', 'Scope: src/pass.txt', 'Done-when: `exit 0`')
  New-Brief $repo 't-bad' @('Mock: badscope', 'Scope: src/bad.txt', 'Done-when: `exit 0`')
  Assert-Contains (Invoke-Orch 'dispatch.ps1' -Agent mock -Id 't-pass' -Root $repo) 'DISPATCHED mock t-pass' 't-pass dispatched'
  Assert-Contains (Invoke-Orch 'dispatch.ps1' -Agent mock -Id 't-bad' -Root $repo) 'DISPATCHED mock t-bad' 't-bad dispatched'
  Assert-True ((Wait-Result $repo 't-pass') -and (Wait-Result $repo 't-bad')) 'both mock tasks finished'

  # Record an already-seen message before wait.ps1 advances messages.seen.
  Add-Content (Join-Path $repo '.orch/messages.md') '[mock/t-pass] already-seen-note' -Encoding utf8
  $w = Invoke-Orch 'wait.ps1' -Ids 't-pass,t-bad' -Timeout 0 -Root $repo
  Assert-Contains $w 'CHECK: pass' 't-pass check passed'
  Assert-Contains $w 'SCOPE: OUTSIDE scope' 't-bad reported OUTSIDE scope'

  $seenBefore = Get-Content (Join-Path $repo '.orch/logs/messages.seen') -Raw

  # Append an unseen message containing untrusted HTML/script content.
  Add-Content (Join-Path $repo '.orch/messages.md') '[mock/t-bad] unseen-tail <script>alert(2)</script>' -Encoding utf8

  # 2. Populate > 30 events and include a task id with <script> in events.jsonl (and as a task file on non-Windows).
  $evPath = Join-Path $repo '.orch/events.jsonl'
  for ($i = 1; $i -le 35; $i++) {
    $evObj = @{ t = (Get-Date).AddSeconds($i).ToString('o'); ev = 'ping'; id = "ev-task-$i"; seq = $i }
    Add-Content $evPath ($evObj | ConvertTo-Json -Compress) -Encoding utf8
  }
  $xssId = 'evil<script>alert(1)</script>'
  $xssEv = @{ t = (Get-Date).AddSeconds(36).ToString('o'); ev = 'dispatch'; id = $xssId; agent = 'mock' }
  Add-Content $evPath ($xssEv | ConvertTo-Json -Compress) -Encoding utf8

  if ($env:OS -ne 'Windows_NT') {
    New-Brief $repo $xssId @('Scope: none')
  }

  # 3. Generate the dashboard (before any queued task, Queued card should be absent).
  $dashOut = Invoke-Orch 'dashboard.ps1' -Root $repo
  $dashPath = Join-Path $repo '.orch/dashboard.html'
  Assert-True (Test-Path $dashPath) "dashboard.html was created ($dashOut)"

  $html0 = [IO.File]::ReadAllText($dashPath, [System.Text.Encoding]::UTF8)
  Assert-NotContains $html0 'data-filter="queued"' 'Queued card is omitted when no queued/pending tasks exist'

  # Add an OpenCode-style step_finish log line to verify Get-LogTokens integration and add a pending/queued task.
  $tokLine = '{"type":"step_finish","part":{"tokens":{"input":100,"output":50,"reasoning":10,"cache":{"read":20}},"cost":0.0123}}'
  Add-Content (Join-Path $repo '.orch/logs/t-pass.log') $tokLine -Encoding utf8
  New-Brief $repo 't-queued' @('Scope: q.txt')

  # Regenerate the dashboard and verify updated content.
  $dashOut = Invoke-Orch 'dashboard.ps1' -Root $repo
  $html = [IO.File]::ReadAllText($dashPath, [System.Text.Encoding]::UTF8)

  # Task ids, states, check/scope results.
  Assert-Contains $html 't-pass' 'dashboard contains t-pass id'
  Assert-Contains $html 't-bad' 'dashboard contains t-bad id'
  Assert-Contains $html '>done<' 'dashboard contains done state'
  Assert-Contains $html 'OUTSIDE scope' 'dashboard contains OUTSIDE scope result'
  Assert-Contains $html 'outside-t-bad.txt' 'dashboard names outside-t-bad.txt'

  # Self-contained HTML: no http(s):// asset references, meta refresh 5s, prefers-color-scheme.
  Assert-True ($html -notmatch 'https?://') 'dashboard has no http(s):// asset references'
  Assert-Contains $html '<meta http-equiv="refresh" content="5">' 'dashboard has 5s meta refresh'
  Assert-Contains $html 'prefers-color-scheme: dark' 'dashboard supports dark mode via prefers-color-scheme'

  # Per-agent panel + queued counter when present.
  Assert-Contains $html 'Per-Agent Summary' 'dashboard has per-agent panel'
  Assert-Contains $html '100%' 'dashboard shows check pass rate for mock agent'
  Assert-Contains $html '160' 'dashboard shows worker token total from Get-LogTokens'
  Assert-Contains $html 'data-filter="queued"' 'dashboard shows Queued card when queued/pending tasks exist'

  # Events (last 30 only: seq 6..35 + xss event -> ev-task-1..ev-task-6? 35+1 = 36 added + earlier events -> ev-task-1 is outside last 30).
  Assert-Contains $html 'ev-task-35' 'dashboard shows newest events'
  Assert-NotContains $html '"ev-task-1"' 'dashboard caps events at last 30 (oldest dropped)'
  Assert-NotContains $html '>ev-task-1<' 'dashboard caps events at last 30 (ev-task-1 not in list)'

  # Unseen tail of messages.md without altering messages.seen.
  Assert-Contains $html 'unseen-tail' 'dashboard shows unseen tail of messages.md'
  Assert-NotContains $html 'already-seen-note' 'dashboard omits already-seen messages'
  $seenAfter = Get-Content (Join-Path $repo '.orch/logs/messages.seen') -Raw
  Assert-True ($seenBefore -eq $seenAfter) 'dashboard does not modify logs/messages.seen'

  # Escaping of <script> in task id / event id / message.
  Assert-Contains $html 'evil&lt;script&gt;alert(1)&lt;/script&gt;' 'task id containing <script> is HTML-escaped'
  Assert-NotContains $html '<script>alert(1)</script>' 'raw <script>alert(1)</script> is not present in HTML'
  Assert-Contains $html 'unseen-tail &lt;script&gt;alert(2)&lt;/script&gt;' 'message containing <script> is HTML-escaped'
  Assert-NotContains $html '<script>alert(2)</script>' 'raw <script>alert(2)</script> is not present in HTML'

  # Atomic swap left no leftover .tmp files.
  $tmps = @(Get-ChildItem (Join-Path $repo '.orch') -Filter 'dashboard.html.*.tmp' -ErrorAction SilentlyContinue)
  Assert-True ($tmps.Count -eq 0) 'no leftover temp files in .orch/'

  # commands/dashboard.md exists and runs dashboard.ps1 with -Open.
  $cmdPath = Join-Path $script:RepoRoot 'commands/dashboard.md'
  Assert-True (Test-Path $cmdPath) 'commands/dashboard.md exists'
  $cmdText = Get-Content $cmdPath -Raw
  Assert-Contains $cmdText 'dashboard.ps1' 'commands/dashboard.md references dashboard.ps1'
  Assert-Contains $cmdText '-Open' 'commands/dashboard.md passes -Open'
} finally {
  Remove-TestRepos
}

Complete-Test 'dashboard.ps1 generates self-contained, escaped HTML dashboard'
