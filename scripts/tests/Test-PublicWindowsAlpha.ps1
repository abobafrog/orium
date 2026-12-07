# CI-only runtime acceptance for a fixed, hash-pinned public Windows package.
# Test fixtures stay under a fresh temporary LOCALAPPDATA. No services/listeners/GUI.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][ValidatePattern('^[0-9][A-Za-z0-9.-]{0,63}$')][string]$ReleaseVersion,
    [Parameter(Mandatory=$true)][ValidatePattern('^[0-9a-f]{64}$')][string]$ExpectedSha256,
    [Parameter(Mandatory=$true)][string]$ReportPath
)
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Windows runtime required.' }
$caseRoot = Join-Path ([IO.Path]::GetTempPath()) ('orium-public-smoke-' + [Guid]::NewGuid().ToString('N'))
$oldLocalAppData = $env:LOCALAPPDATA
$cases = [Collections.Generic.List[string]]::new()
$report = [ordered]@{
    release = $ReleaseVersion
    package_sha256 = $ExpectedSha256
    scope = 'Windows CI runtime; no GUI, SSH connection, service or listener'
    powershell = $PSVersionTable.PSVersion.ToString()
    status = 'running'
    cases = @()
}
function Invoke-BoundedHost {
    param([string]$Executable, [string[]]$CommandArguments, [string]$InputText = '')
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $Executable
    $start.Arguments = $CommandArguments -join ' '
    $start.UseShellExecute = $false
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $start
    $previousInputEncoding = [Console]::InputEncoding
    try {
        # Framework Process creates its stdin writer from Console.InputEncoding.
        # Specify UTF-8 without a BOM before Start, including on PowerShell 5.1.
        [Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
        [void]$process.Start()
        $readOutput = $process.StandardOutput.ReadToEndAsync()
        $readError = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.Write($InputText)
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(15000)) { $process.Kill(); throw 'Host command timeout.' }
        $stdout = $readOutput.GetAwaiter().GetResult()
        $stderr = $readError.GetAwaiter().GetResult()
        if ($stdout.Length -gt 8192 -or $stderr.Length -gt 8192) { throw 'Host output exceeds test bound.' }
        return [PSCustomObject]@{ code = $process.ExitCode; stdout = $stdout; stderr = $stderr }
    } finally {
        $process.Dispose()
        [Console]::InputEncoding = $previousInputEncoding
    }
}
function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
try {
    [void][IO.Directory]::CreateDirectory($caseRoot)
    $env:LOCALAPPDATA = Join-Path $caseRoot 'localappdata'
    [void][IO.Directory]::CreateDirectory($env:LOCALAPPDATA)
    $extract = Join-Path $caseRoot 'package'
    $download = Join-Path $PSScriptRoot '../windows/Download-ORIUM.ps1'
    $url = 'https://github.com/abobafrog/orium-releases/releases/download/v' + $ReleaseVersion + '/ORIUM-Host-Windows-x86_64-' + $ReleaseVersion + '.zip'
    & $download -Uri $url -ExpectedSha256 $ExpectedSha256 -Output $extract
    $cases.Add('hash-pinned-public-download')
    $binary = Join-Path $extract 'orium-host.exe'
    $binaryHash = (Get-FileHash -LiteralPath $binary -Algorithm SHA256).Hash.ToLowerInvariant()
    $report.executable_sha256 = $binaryHash
    $infoResult = Invoke-BoundedHost $binary @('information')
    Assert-True ($infoResult.code -eq 0) 'Information command failed.'
    $info = $infoResult.stdout | ConvertFrom-Json
    Assert-True ($info.operating_system -eq 'windows' -and $info.binary_architecture -eq 'x86_64' -and $info.build_id -eq $ReleaseVersion) 'Wrong package platform/build ID.'
    $cases.Add('native-windows-information')
    $storage = Invoke-BoundedHost $binary @('storage-check','-') 'test fixture; no credentials'
    Assert-True ($storage.code -eq 0) 'DPAPI current-user roundtrip failed.'
    $cases.Add('dpapi-current-user-roundtrip')
    foreach ($attempt in 1,2) {
        $install = Invoke-BoundedHost $binary @('install')
        Assert-True ($install.code -eq 0) 'Per-user install/idempotence failed.'
    }
    $installed = Join-Path $env:LOCALAPPDATA ('ORIUM/versions/' + $ReleaseVersion + '/orium-host.exe')
    Assert-True ((Get-FileHash -LiteralPath $installed -Algorithm SHA256).Hash.ToLowerInvariant() -eq $binaryHash) 'Installed bytes differ.'
    $installedInfo = Invoke-BoundedHost $installed @('information')
    Assert-True ($installedInfo.code -eq 0) 'Installed binary did not execute.'
    $cases.Add('per-user-idempotent-install-and-installed-runtime')
    # Mutate only this disposable installed copy; the original package binary is retained.
    $differentLength = (Get-Item -LiteralPath $installed).Length + 1
    $append = [IO.File]::Open($installed,[IO.FileMode]::Append)
    try { $append.WriteByte(0) } finally { $append.Dispose() }
    $conflict = Invoke-BoundedHost $binary @('install')
    Assert-True ($conflict.code -ne 0) 'Conflicting installed binary was overwritten.'
    Assert-True ((Get-Item -LiteralPath $installed).Length -eq $differentLength) 'Conflict bytes changed.'
    $cases.Add('existing-different-binary-refused')
    # Keyless loopback-only test profile. We only validate/protect it; never run it.
    $fixtureProfileJson = '{"version":1,"ssh":"127.0.0.1:22","lan":"127.0.0.1:19231"}'
    $import = Invoke-BoundedHost $binary @('profile-import','-') $fixtureProfileJson
    Assert-True ($import.code -eq 0) ('Profile import failed with exit ' + $import.code + ': ' + $import.stderr)
    $check = Invoke-BoundedHost $binary @('profile-check')
    Assert-True ($check.code -eq 0) 'Protected profile load failed.'
    $protectedPath = Join-Path $env:LOCALAPPDATA 'ORIUM/credentials/host.dpapi'
    $protected = [IO.File]::ReadAllBytes($protectedPath)
    $protectedHash = (Get-FileHash -LiteralPath $protectedPath -Algorithm SHA256).Hash
    Assert-True ([Text.Encoding]::UTF8.GetString($protected) -notlike '*127.0.0.1*') 'Protected profile contains plaintext fixture.'
    $again = Invoke-BoundedHost $binary @('profile-import','-') $fixtureProfileJson
    Assert-True ($again.code -ne 0) 'Existing profile was overwritten.'
    Assert-True ((Get-FileHash -LiteralPath $protectedPath -Algorithm SHA256).Hash -eq $protectedHash) 'Existing protected bytes changed.'
    $cases.Add('protected-profile-roundtrip-and-no-overwrite')
    $corrupt = [byte[]]$protected.Clone()
    $offset = [int][Math]::Floor($corrupt.Length / 2)
    $corrupt[$offset] = $corrupt[$offset] -bxor 1
    [IO.File]::WriteAllBytes($protectedPath,$corrupt)
    $tampered = Invoke-BoundedHost $binary @('profile-check')
    Assert-True ($tampered.code -ne 0) 'Tampered DPAPI profile was accepted.'
    $cases.Add('tampered-dpapi-profile-refused')
    $report.status = 'passed'
} catch {
    $report.status = 'failed'
    $report.failure_type = $_.Exception.GetType().Name
    throw
} finally {
    $report.cases = @($cases.ToArray())
    [IO.File]::WriteAllText([IO.Path]::GetFullPath($ReportPath),($report | ConvertTo-Json -Depth 4))
    if ($null -eq $oldLocalAppData) { Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue }
    else { $env:LOCALAPPDATA = $oldLocalAppData }
    if (Test-Path -LiteralPath $caseRoot) { Remove-Item -LiteralPath $caseRoot -Recurse -Force }
}
'Windows public package smoke passed: ' + $cases.Count + ' cases. GUI/SSH acceptance remains separate.'
