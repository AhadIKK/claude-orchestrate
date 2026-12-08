# sessions.ps1: the cross-project worker sessions page.
#  - dispatch registers the project root once (no duplicates) in ORCH_PROJECTS
#  - the page lists live tasks from every registered project (done and running) and history-only (archived) tasks,
#    skips briefs that were never dispatched, escapes HTML, and counts states in the cards
#  - -Add registers a project by hand; -Out writes where asked
# Runs on Windows PowerShell 5.1 and pwsh 7.
. "$PSScriptRoot/_lib/harness.ps1"
# own registry and history: under run.ps1 the other tests share theirs, and this test counts exact rows
$sessTmp = Join-Path ([IO.Path]::GetTempPath()) ('orch-sess-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $sessTmp | Out-Null
$env:ORCH_PROJECTS = Join-Path $sessTmp 'projects.txt'; $env:ORCH_HISTORY = Join-Path $sessTmp 'history.jsonl'
[void]$script:TestDirs.Add($sessTmp)
try {
  Use-MockAgent
  $a = New-TestRepo; $b = New-TestRepo; $c = New-TestRepo
  New-Brief $a 'sa-done' @('Goal: x', 'Scope: a.txt', 'Mock: ok', 'Done-when: `Test-Path a.txt`')
  New-Brief $a 'sa-draft' @('Goal: never dispatched', 'Scope: z.txt')
  New-Brief $b 'sb-run' @('Goal: x', 'Scope: b.txt', 'Mock: hang')
  New-Brief $b 'sb-second' @('Goal: x', 'Scope: b2.txt', 'Mock: ok')
  Assert-Contains (Invoke-Orch dispatch.ps1 -Agent mock -Id sa-done -Root $a) 'DISPATCHED' 'project A task dispatched'
  Assert-Contains (Invoke-Orch dispatch.ps1 -Agent mock -Id sb-run -Root $b) 'DISPATCHED' 'project B hanging task dispatched'
  Assert-Contains (Invoke-Orch dispatch.ps1 -Agent mock -Id sb-second -Root $b) 'DISPATCHED' 'second task in project B dispatched'

  $reg = @(Get-Content $env:ORCH_PROJECTS | Where-Object { $_ })
  Assert-True ($reg.Count -eq 2) "registry has each project once (got $($reg.Count): $($reg -join '; '))"

  $null = Wait-Until { Test-Path (Join-Path $a '.orch/results/sa-done.md') } 60
  $null = Invoke-Orch wait.ps1 -Root $a
  $null = Wait-Until { Test-Path (Join-Path $b '.orch/results/sb-second.md') } 60

  # a task only in the history (its project folder is gone); its model carries HTML to check escaping
  $gone = Join-Path ([IO.Path]::GetTempPath()) 'orch-sessions-gone-project'
  $rec = [ordered]@{ t = (Get-Date).AddHours(-3).ToString('o'); project = 'gone-proj'; root = $gone; id = 'old-task'; agent = 'oc'
    model = '<b>evil</b>'; kind = 'docs'; check = 'pass'; scope = 'ok'; minutes = 4.5; readonly = $false }
  Add-Content $env:ORCH_HISTORY ($rec | ConvertTo-Json -Compress) -Encoding utf8

  # project C never dispatched here: -Add registers it; its brief was never dispatched, so it adds no session
  New-Brief $c 'sc-draft' @('Goal: x', 'Scope: c.txt')
  $outFile = Join-Path (Split-Path $env:ORCH_PROJECTS -Parent) ('orch-sessions-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.html')
  [void]$script:TestDirs.Add($outFile)
  $out = Invoke-Orch sessions.ps1 -Out $outFile -Add $c
  Assert-Contains $out "SESSIONS $outFile" 'reports the page path'
  Assert-True (Test-Path $outFile) 'page written to -Out'
  Assert-True (@(Get-Content $env:ORCH_PROJECTS | Where-Object { $_ }).Count -eq 3) '-Add registered project C'
  $html = Get-Content $outFile -Raw -Encoding utf8

  Assert-Contains $html '>sa-done<' 'lists the done task of project A'
  Assert-Contains $html '>sb-run<' 'lists the running task of project B'
  Assert-Contains $html '>sb-second<' 'lists the second task of project B'
  Assert-Contains $html (Split-Path $a -Leaf) 'shows project A by name'
  Assert-Contains $html (Split-Path $b -Leaf) 'shows project B by name'
  Assert-NotContains $html 'sa-draft' 'skips a brief that was never dispatched'
  Assert-NotContains $html 'sc-draft' 'skips a never-dispatched brief in an added project'
  Assert-Contains $html '>old-task<' 'lists the history-only task'
  Assert-Contains $html '>archived<' 'history-only task shows as archived'
  Assert-Contains $html '&lt;b&gt;evil&lt;/b&gt;' 'escapes HTML from the history'
  Assert-NotContains $html '<b>evil</b>' 'no raw HTML from the history'
  Assert-True ($html -match 'data-filter="active"><span class="lbl">Running</span><span class="val">1<') 'Running card counts the hanging task'
  Assert-True ($html -match 'data-filter="archived"><span class="lbl">Archived</span><span class="val">1<') 'Archived card counts 1'
  Assert-True ($html -match 'data-filter="all"><span class="lbl">All sessions</span><span class="val">4<') 'All sessions counts 4'
  Assert-Contains $html '3 project(s)' 'header counts the 3 projects with an .orch folder'
  Assert-NotContains $html 'http-equiv="refresh"' 'a one-off snapshot does not auto-reload'
  Assert-Contains $html 'snapshot (run sessions.ps1 -Watch' 'a one-off page says it is a snapshot'
  Assert-True ($html -notmatch 'https?://') 'self-contained (no external assets)'
  Assert-True ($html.IndexOf('>sb-run<') -lt $html.IndexOf('>sa-done<')) 'running sessions are listed first'

  # the verify history line now records the project root, so a later sessions run can find the project
  $hl = @(Get-Content $env:ORCH_HISTORY | Where-Object { $_ -match '"id":"sa-done"' })
  Assert-True ($hl.Count -ge 1 -and (($hl[-1] | ConvertFrom-Json).root -eq $a)) 'history records the project root'

  $null = Invoke-Orch cancel.ps1 -Id sb-run -Root $b
} finally { Remove-TestRepos }
Complete-Test 'sessions.ps1 lists worker sessions across projects'
