<#
Fake container engine for tests/test-sandbox.ps1 (Docker is not needed). Invoked by run-worker.ps1 as:
  <shell> -NoProfile -File fake-docker.ps1 run --rm -i [--network n] -v <host>:/work -v <host>:/orch -w /work [-e X]... <image> <cmd> <args>...
Records its argv (one per line) to $env:FAKE_DOCKER_LOG, maps container paths (/work, /orch, any -v target) back to
the mounted host paths, cds to the -w directory and runs the command on the host. Exits with the command's exit code.
#>
$ErrorActionPreference = 'Stop'
if ($env:FAKE_DOCKER_LOG) { Set-Content $env:FAKE_DOCKER_LOG @($args | ForEach-Object { "$_" }) -Encoding utf8 }
$i = 0
if ($args.Count -and $args[0] -eq 'run') { $i = 1 }
$mounts = @(); $wd = $null
$valued = '--network', '-v', '--volume', '-w', '--workdir', '-e', '--env', '--name', '-u', '--user', '--entrypoint'
for (; $i -lt $args.Count; $i++) {
  $a = "$($args[$i])"
  if ($a -in $valued) {
    $v = "$($args[++$i])"
    if ($a -in '-v', '--volume') {
      # host:container[:opts]; the host part may contain a drive letter (C:/x)
      $m = [regex]::Match($v, '^(.+?):(/[^:]*)(:[a-z,]+)?$')
      if ($m.Success) { $mounts += [pscustomobject]@{ Host = $m.Groups[1].Value; Ctr = $m.Groups[2].Value } }
    } elseif ($a -in '-w', '--workdir') { $wd = $v }
    continue
  }
  if ($a.StartsWith('-')) { continue }   # --rm, -i, -t
  break
}
if ($i -ge $args.Count) { Write-Output 'fake-docker: no image'; exit 125 }
$image = $args[$i]; $cmd = @($args | Select-Object -Skip ($i + 1))
$mounts = @($mounts | Sort-Object { $_.Ctr.Length } -Descending)
function ConvertTo-HostPath([string]$s) {
  foreach ($m in $mounts) {
    $s = [regex]::Replace($s, '(?<![\w.])' + [regex]::Escape($m.Ctr) + '(?=$|[/"''\s`),;:.])', $m.Host.Replace('$', '$$'))
  }
  $s
}
$cmd = @($cmd | ForEach-Object { ConvertTo-HostPath "$_" })
if ($wd) { Set-Location (ConvertTo-HostPath $wd) }
Write-Output "fake-docker: image=$image cmd=$($cmd[0])"
$exe = $cmd[0]; $rest = @($cmd | Select-Object -Skip 1)
& $exe @rest
exit $LASTEXITCODE
