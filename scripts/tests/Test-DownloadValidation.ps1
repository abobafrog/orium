# No network: every case must be rejected before constructing an HTTP client.
$ErrorActionPreference = 'Stop'
$scriptPath = '/workspace/Download-ORIUM.ps1'
$invalid = @(
    'http://github.com/owner/repo/releases/download/v1/ORIUM-Host-Windows-x86_64-1.zip',
    'https://example.com/owner/repo/releases/download/v1/ORIUM-Host-Windows-x86_64-1.zip',
    'https://github.com/owner/repo/releases/download/latest/ORIUM-Host-Windows-x86_64-1.zip',
    'https://github.com:444/owner/repo/releases/download/v1/ORIUM-Host-Windows-x86_64-1.zip',
    'https://github.com/owner/repo/releases/download/v1/ORIUM-Host-Windows-x86_64-1.zip?token=fixture'
)
foreach ($address in $invalid) {
    $rejected = $false
    try { & $scriptPath -Uri $address -ExpectedSha256 ('0' * 64) -Output '/tmp/must-not-create' }
    catch {
        if ($_.Exception.Message -ne 'Use an exact HTTPS GitHub release asset URL with a fixed version.') { throw }
        $rejected = $true
    }
    if (-not $rejected) { throw 'Unsafe URL accepted.' }
}
if (Test-Path -LiteralPath '/tmp/must-not-create') { throw 'Rejected request wrote output.' }
$sums = ('a' * 64) + "  orium-host.exe`n"
if ($sums -cnotmatch '^([a-f0-9]{64})  orium-host\.exe\r?\n$') { throw 'Checksum fixture rejected.' }
if ($Matches[1] -cne ('a' * 64)) { throw 'Checksum extraction failed.' }
'5 unsafe download URLs rejected before network/output; checksum extraction passed'
