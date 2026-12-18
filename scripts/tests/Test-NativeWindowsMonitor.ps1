# No SSH, service, network, registry or credential mutations.
param([Parameter(Mandatory=$true)][string]$Binary)
$ErrorActionPreference='Stop'
$info = (& $Binary information | ConvertFrom-Json)
if ($LASTEXITCODE -ne 0 -or $info.operating_system -ne 'windows' -or 'monitor.windows.snapshot.v1' -notin $info.capabilities) { throw 'Windows monitor capability missing' }
$last=$null
for ($i=0;$i -lt 2;$i++) {
    $raw=(& $Binary monitor-snapshot | Out-String)
    if ($LASTEXITCODE -ne 0 -or $raw.Length -gt 8192) { throw 'Snapshot failed or unbounded output' }
    $s=($raw | ConvertFrom-Json)
    if ($s.version -ne 1 -or $s.timestamp_ms -le 0) { throw 'Invalid version/timestamp' }
    if ($null -eq $s.memory_total -or $s.memory_total -le 0 -or $s.memory_available -gt $s.memory_total) { throw 'Invalid native memory counters' }
    if ($null -ne $s.cpu_percent -and ($s.cpu_percent -lt 0 -or $s.cpu_percent -gt 100)) { throw 'Invalid CPU delta' }
    if ($null -ne $s.disk_total -and ($s.disk_total -le 0 -or $s.disk_available -gt $s.disk_total)) { throw 'Invalid system volume' }
    if ($last -and ($s.timestamp_ms -lt $last.timestamp_ms -or $s.uptime_seconds -lt $last.uptime_seconds)) { throw 'Counters went backwards' }
    $last=$s
}
Write-Output 'Native Windows monitoring: capability, real memory, CPU delta, system volume, bounded JSON and monotonic uptime passed.'
# Exercise the exact fixed client command under cmd.exe (standard OpenSSH shell).
# Only this process's LOCALAPPDATA is redirected to an isolated test directory.
$original=$env:LOCALAPPDATA
$temporary=Join-Path ([IO.Path]::GetTempPath()) ('orium-monitor-test-'+[guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path $temporary | Out-Null
    $env:LOCALAPPDATA=$temporary
    & $Binary install | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Isolated per-user install failed' }
    $source=Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '../../crates/core/src/workspace.rs')
    $match=[regex]::Match($source,'(?s)fn windows_metrics_command\(\).*?r#"(.*?)"#')
    if (-not $match.Success) { throw 'Fixed SSH command not found' }
    $command=$match.Groups[1].Value
    $raw=(& cmd.exe /d /s /c $command | Out-String)
    if ($LASTEXITCODE -ne 0) { throw 'Fixed client command failed under cmd.exe' }
    $sample=$raw | ConvertFrom-Json
    if ($sample.version -ne 1 -or $sample.memory_total -le 0) { throw 'Fixed command did not return real metrics' }
    for ($i=0;$i -lt 65;$i++) { New-Item -ItemType Directory -Path (Join-Path $temporary "ORIUM/versions/fixture-$i") | Out-Null }
    & cmd.exe /d /s /c $command | Out-Null
    if ($LASTEXITCODE -eq 0) { throw 'Version-directory bound was not enforced' }
    Write-Output 'Fixed pinned-SSH command payload: isolated installation, real snapshot and directory bound passed.'
} finally {
    $env:LOCALAPPDATA=$original
    if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Recurse -Force }
}
