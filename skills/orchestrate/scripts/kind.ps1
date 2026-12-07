# Task-kind inference, shared by verify.ps1 (history) and route.ps1. Dot-source:  . "$PSScriptRoot/kind.ps1"
# Self-contained (no lib.ps1 needed). Works on Windows PowerShell 5.1 and PowerShell 7.
$script:TaskKinds = @('tests', 'ui', 'backend', 'refactor', 'docs', 'research', 'review', 'other')

# Kind of a task: the brief's "Kind:" line if it names a known kind, else inferred:
#   read-only -> research; every Scope path under test/tests/spec or named *test* -> tests;
#   mostly .css/.scss/.html/.tsx/.jsx/.vue/.svelte -> ui; mostly .md/.txt -> docs; else other.
# $Scope (e.g. the dispatch-time snapshot from the meta) wins over the brief's Scope line when given.
function Get-TaskKind([string]$BriefPath, [string[]]$Scope = $null, [bool]$ReadOnly = $false) {
  $lines = @()
  if ($BriefPath -and (Test-Path -LiteralPath $BriefPath)) { $lines = @(Get-Content -LiteralPath $BriefPath) }
  $kindLine = $lines | Where-Object { $_ -match '^\s*\**Kind\**\s*:' } | Select-Object -First 1
  if ($kindLine) {
    $k = (($kindLine -replace '^\s*\**Kind\**\s*:\s*\**', '').Trim().Trim('*', '`', '.').Trim() -split '[\s,;/]+')[0].ToLower()
    if ($script:TaskKinds -contains $k) { return $k }
  }
  if ($null -eq $Scope -or @($Scope | Where-Object { $_ }).Count -eq 0) {
    $sl = $lines | Where-Object { $_ -match '^\s*\**Scope\**\s*:' } | Select-Object -First 1
    $Scope = @()
    if ($sl) {
      $v = ($sl -replace '^\s*\**Scope\**\s*:\s*\**', '').Trim()
      if ($v -match 'read-only|readonly|^none\b') { $Scope = @('(read-only)') }
      else { $Scope = @($v -split '[,;]' | ForEach-Object { $_.Trim().Trim('`', '"', "'", '*').Trim() } | Where-Object { $_ }) }
    }
  }
  $paths = @($Scope | Where-Object { $_ } | ForEach-Object { ("$_".Replace('\', '/') -replace '^\./', '').TrimEnd('/').ToLower() })
  if ($ReadOnly -or $paths -contains '(read-only)') { return 'research' }
  if ($paths.Count -eq 0) { return 'other' }

  $test = @($paths | Where-Object {
    $leaf = ($_ -split '/')[-1]
    ("/$_/" -match '/(test|tests|spec)/') -or $leaf -like '*test*' })
  if ($test.Count -eq $paths.Count) { return 'tests' }
  $ui = @($paths | Where-Object { $_ -match '\.(css|scss|html|tsx|jsx|vue|svelte)$' })
  if ($ui.Count * 2 -gt $paths.Count) { return 'ui' }
  $docs = @($paths | Where-Object { $_ -match '\.(md|txt)$' })
  if ($docs.Count * 2 -gt $paths.Count) { return 'docs' }
  return 'other'
}

# Cross-project history file (one JSON line per verification).
function Get-HistoryPath {
  if ($env:ORCH_HISTORY) { return $env:ORCH_HISTORY }
  Join-Path $HOME '.claude/orchestrate/history.jsonl'
}
