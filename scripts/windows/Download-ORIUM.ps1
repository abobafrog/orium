# Fixed-version HTTPS download, independently supplied hash, no execution policy changes.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][Uri]$Uri,
    [Parameter(Mandatory=$true)][ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$ExpectedSha256,
    [Parameter(Mandatory=$true)][string]$Output,
    [switch]$Install
)
$ErrorActionPreference = 'Stop'
if ($Uri.Scheme -cne 'https' -or $Uri.Port -ne 443 -or $Uri.Host -cne 'github.com' -or $Uri.UserInfo -or $Uri.Query -or $Uri.Fragment -or
    $Uri.AbsolutePath -cnotmatch '^/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/releases/download/v?[0-9][A-Za-z0-9_.-]*/ORIUM-Host-Windows-x86_64-[A-Za-z0-9_.-]+\.zip$') {
    throw 'Use an exact HTTPS GitHub release asset URL with a fixed version.'
}
$target = [IO.Path]::GetFullPath($Output)
if (Test-Path -LiteralPath $target) { throw 'Output exists; choose an empty directory.' }
Add-Type -AssemblyName System.Net.Http
Add-Type -AssemblyName System.IO.Compression.FileSystem
$handler = [System.Net.Http.HttpClientHandler]::new()
$handler.AllowAutoRedirect = $false
$client = [System.Net.Http.HttpClient]::new($handler)
$client.Timeout = [TimeSpan]::FromSeconds(90)
$temporary = Join-Path ([IO.Path]::GetTempPath()) ('orium-download-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($temporary) | Out-Null
$archivePath = Join-Path $temporary 'release.zip'
$response = $null
$download = $null
$stream = $null
$archive = $null
try {
    $current = $Uri
    for ($redirect = 0; $redirect -le 5; $redirect++) {
        if ($current.Scheme -cne 'https' -or $current.Port -ne 443 -or $current.UserInfo -or $current.Host -cnotin @('github.com','release-assets.githubusercontent.com','objects.githubusercontent.com')) {
            throw 'Unexpected release download destination.'
        }
        $response = $client.GetAsync($current,[System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        if ([int]$response.StatusCode -in @(301,302,303,307,308)) {
            $next = $response.Headers.Location
            if (-not $next) { throw 'Missing redirect destination.' }
            $current = [Uri]::new($current,$next)
            $response.Dispose(); $response = $null
            continue
        }
        $response.EnsureSuccessStatusCode() | Out-Null
        break
    }
    if (-not $response -or -not $response.IsSuccessStatusCode) { throw 'Too many download redirects.' }
    if ($response.Content.Headers.ContentLength -gt 134217728) { throw 'Archive too large.' }
    $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
    $download = [IO.File]::Open($archivePath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    $buffer = New-Object byte[] 65536
    $received = 0
    $deadline = [DateTime]::UtcNow.AddSeconds(90)
    while ($true) {
        $read = $stream.ReadAsync($buffer,0,$buffer.Length)
        if (-not $read.Wait(15000)) { throw 'Download read timed out.' }
        $count = $read.GetAwaiter().GetResult()
        if ($count -eq 0) { break }
        $received += $count
        if ($received -gt 134217728 -or [DateTime]::UtcNow -gt $deadline) { throw 'Download exceeded its size/time limit.' }
        $download.Write($buffer,0,$count)
    }
    $download.Dispose(); $download = $null
    if ((Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash -ine $ExpectedSha256) { throw 'SHA256 mismatch.' }
    $archive = [IO.Compression.ZipFile]::OpenRead($archivePath)
    $allowed = @('orium-host.exe','INSTALL.txt','SHA256SUMS.txt','LICENSE.txt','THIRD-PARTY-NOTICES.txt')
    if ($archive.Entries.Count -ne 5) { throw 'Unexpected archive contents.' }
    $seen = @{}
    foreach ($entry in $archive.Entries) {
        if ($entry.FullName -cnotin $allowed -or $seen.ContainsKey($entry.FullName) -or $entry.Length -gt 134217728 -or ($entry.FullName -ceq 'THIRD-PARTY-NOTICES.txt' -and $entry.Length -gt 8388608) -or ($entry.FullName -cnotin @('orium-host.exe','THIRD-PARTY-NOTICES.txt') -and $entry.Length -gt 65536)) { throw 'Unsafe archive entry.' }
        $seen[$entry.FullName] = $true
    }
    $archive.Dispose(); $archive = $null
    [IO.Compression.ZipFile]::ExtractToDirectory($archivePath,$target)
    $binary = Join-Path $target 'orium-host.exe'
    $sums = Get-Content -LiteralPath (Join-Path $target 'SHA256SUMS.txt') -Raw
    if ($sums -cnotmatch '^([a-f0-9]{64})  orium-host\.exe\r?\n$') { throw 'Invalid binary checksum manifest.' }
    if ((Get-FileHash -LiteralPath $binary -Algorithm SHA256).Hash -ine $Matches[1]) { throw 'Binary SHA256 mismatch.' }
    Write-Output 'Verified release extracted. Read INSTALL.txt before configuring access.'
    if ($Install) {
        & $binary install
        if ($LASTEXITCODE -ne 0) { throw 'The local installer declined installation.' }
    }
} finally {
    if ($archive) { $archive.Dispose() }
    if ($download) { $download.Dispose() }
    if ($stream) { $stream.Dispose() }
    if ($response) { $response.Dispose() }
    $client.Dispose(); $handler.Dispose()
    Remove-Item -LiteralPath $temporary -Recurse -Force
}
