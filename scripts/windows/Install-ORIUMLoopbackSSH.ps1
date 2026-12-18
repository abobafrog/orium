# Owner-reviewed setup. Does NOT run the upstream installer or change PATH/firewall/VPN.
[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$OpenSshArchive,
 [Parameter(Mandatory=$true)][string]$PublicKey,
 [string]$UserName = 'Admin',
 [switch]$Install
)
$ErrorActionPreference = 'Stop'
$expected = 'B67FF8BECD203502190EC42AC7787C24C2CD3325ED7700485FE7A1C83D2A7957'
$bin = 'C:\Program Files\ORIUM OpenSSH\10.4.0.0p1-Preview'
$data = 'C:\ProgramData\ORIUM\SSH'
if (Get-Service sshd -ErrorAction SilentlyContinue) { throw 'Existing sshd preserved. Separate migration review required.' }
if (Get-NetTCPConnection -State Listen -LocalPort 19232 -ErrorAction SilentlyContinue) { throw 'Port 19232 is already occupied.' }
if ((Get-FileHash -LiteralPath $OpenSshArchive -Algorithm SHA256).Hash -ne $expected) { throw 'Official OpenSSH archive checksum mismatch.' }
if ($PublicKey -notmatch '^ssh-ed25519 [A-Za-z0-9+/]{68}$') { throw 'A public Ed25519 key without comments is required.' }
$keyBytes = [Convert]::FromBase64String($PublicKey.Split(' ')[1])
if ($keyBytes.Length -ne 51) { throw 'Invalid public key length.' }
$header = [byte[]](0,0,0,11,115,115,104,45,101,100,50,53,53,49,57,0,0,0,32)
for ($i=0; $i -lt $header.Length; $i++) { if ($header[$i] -ne $keyBytes[$i]) { throw 'Invalid public key structure.' } }
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$account = Get-LocalUser -Name $UserName
if (-not $account.Enabled -or $account.SID.Value -ne $identity.User.Value) { throw 'Run as the same enabled local account that will receive SSH access.' }
if ($UserName -notmatch '^[A-Za-z0-9_.-]{1,32}$') { throw 'Unsupported local account name.' }
if ((Test-Path -LiteralPath $bin) -or (Test-Path -LiteralPath 'C:\ProgramData\ORIUM')) { throw 'Dedicated destination already exists. Nothing overwritten.' }
if (-not $Install) {
 Write-Output 'Review only: new stock sshd service, automatic startup, 127.0.0.1:19232, key-only access for the current local user, thirty-day key expiry.'
 Write-Output 'Protected binaries/config only in Program Files and ProgramData. No existing SSH, firewall, PATH, VPN, routing or Mac profile changes.'
 return
}
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Owner approval and an elevated PowerShell window are required.' }
$utf8 = New-Object Text.UTF8Encoding($false)
function Protect-Directory([string]$path,[bool]$usersRead) {
 $acl = New-Object Security.AccessControl.DirectorySecurity
 $acl.SetAccessRuleProtection($true,$false)
 $admins = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')
 $system = New-Object Security.Principal.SecurityIdentifier('S-1-5-18')
 $acl.SetOwner($admins)
 foreach ($sid in @($admins,$system)) {
  $rule = New-Object Security.AccessControl.FileSystemAccessRule($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow');$acl.AddAccessRule($rule)
 }
 if ($usersRead) {
  $users = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')
  $rule = New-Object Security.AccessControl.FileSystemAccessRule($users,'ReadAndExecute','ContainerInherit,ObjectInherit','None','Allow');$acl.AddAccessRule($rule)
 }
 Set-Acl -LiteralPath $path -AclObject $acl
}
function New-PrivateDirectory([string]$path,[bool]$usersRead) {
 if (Test-Path -LiteralPath $path) { throw 'New directory unexpectedly exists.' }
 $null = New-Item -ItemType Directory -Path $path
 Protect-Directory $path $usersRead
}
function Write-New([string]$path,[string]$text) {
 $bytes = $utf8.GetBytes($text)
 $file = [IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
 try { $file.Write($bytes,0,$bytes.Length); $file.Flush($true) } finally { $file.Dispose() }
}
$createdService = $false
try {
 $programRoot = 'C:\Program Files\ORIUM OpenSSH'
 if (Test-Path -LiteralPath $programRoot) { throw 'Existing ORIUM SSH program folder preserved.' }
 New-PrivateDirectory $programRoot $true
 New-PrivateDirectory $bin $true
 Expand-Archive -LiteralPath $OpenSshArchive -DestinationPath $bin
 $program = Join-Path $bin 'OpenSSH-Win64'
 $files = @(Get-ChildItem -LiteralPath $program -File | Where-Object { $_.Extension -in @('.exe','.dll') })
 if ($files.Count -lt 5) { throw 'Incomplete official archive.' }
 foreach ($file in $files) {
  $signature = Get-AuthenticodeSignature -LiteralPath $file.FullName
  if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation(?:,|$)') { throw 'Microsoft Authenticode validation failed. Setup stopped.' }
 }
 New-PrivateDirectory 'C:\ProgramData\ORIUM' $false
 New-PrivateDirectory $data $false
 $sshd = Join-Path $program 'sshd.exe'; $keygen = Join-Path $program 'ssh-keygen.exe'
 $hostKey = Join-Path $data 'ssh_host_ed25519_key'; $config = Join-Path $data 'sshd_config'
 & $keygen -q -t ed25519 -N '""' -f $hostKey
 if ($LASTEXITCODE -ne 0) { throw 'Host key generation failed.' }
 $expiry = [DateTime]::UtcNow.AddDays(30).ToString("yyyyMMddHHmmss'Z'")
 Write-New (Join-Path $data 'authorized_keys') ('expiry-time="'+$expiry+'",from="127.0.0.1",no-agent-forwarding,no-X11-forwarding '+$PublicKey+' orium-windows-owner'+"`n")
 $hostPath = $hostKey.Replace('\','/');$keyPath = (Join-Path $data 'authorized_keys').Replace('\','/')
 $text = @"
Port 19232
AddressFamily inet
ListenAddress 127.0.0.1
HostKey "$hostPath"
PidFile C:/ProgramData/ORIUM/SSH/sshd.pid
AuthorizedKeysFile "$keyPath"
PubkeyAuthentication yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PermitRootLogin no
StrictModes yes
AllowUsers $($UserName.ToLowerInvariant())
AllowAgentForwarding no
X11Forwarding no
AllowTcpForwarding local
Subsystem sftp internal-sftp
PermitOpen 127.0.0.1:8000
GatewayPorts no
PermitTunnel no
MaxAuthTries 3
MaxSessions 8
MaxStartups 4:30:8
LoginGraceTime 20
ClientAliveInterval 15
ClientAliveCountMax 3
LogLevel ERROR
"@
 Write-New $config ($text+"`n")
 & $sshd -t -f $config
 if ($LASTEXITCODE -ne 0) { throw 'Dedicated SSH configuration rejected.' }
 $settings = & $sshd -T -f $config
 if ($LASTEXITCODE -ne 0) { throw 'Dedicated SSH effective settings unavailable.' }
 $listen = @($settings | Where-Object { $_ -match '(?i)^listenaddress ' })
 if ($listen.Count -ne 1 -or $listen[0] -ne 'listenaddress 127.0.0.1:19232') { throw 'Unexpected listener configuration.' }
 $command = '"'+$sshd+'" -f "'+$config+'"'
 $null = New-Service -Name sshd -DisplayName 'ORIUM dedicated loopback OpenSSH' -BinaryPathName $command -StartupType Automatic
 $createdService = $true
 & sc.exe privs sshd SeAssignPrimaryTokenPrivilege/SeTcbPrivilege/SeBackupPrivilege/SeRestorePrivilege/SeImpersonatePrivilege | Out-Null
 if ($LASTEXITCODE -ne 0) { throw 'Stock SSH service privileges were not configured.' }
 & sc.exe failure sshd reset= 60 actions= restart/3000/restart/10000 | Out-Null
 if ($LASTEXITCODE -ne 0) { throw 'Service restart policy was not configured.' }
 Start-Service sshd
 Start-Sleep -Seconds 2
 $service = Get-CimInstance Win32_Service -Filter "Name='sshd'"
 $listeners = @(Get-NetTCPConnection -State Listen | Where-Object { $_.OwningProcess -eq $service.ProcessId })
 if ($service.State -ne 'Running' -or $listeners.Count -ne 1 -or $listeners[0].LocalAddress -ne '127.0.0.1' -or $listeners[0].LocalPort -ne 19232) { throw 'Exact loopback listener verification failed.' }
 & $keygen -lf ($hostKey+'.pub') -E sha256
 if ($LASTEXITCODE -ne 0) { throw 'Fingerprint unavailable.' }
 Write-Output ('SSH key expiry UTC: '+$expiry)
 Write-Output 'Only the new stock sshd service and dedicated files were created. No firewall, VPN, PATH or existing SSH configuration changed.'
} catch {
 if ($createdService) { Stop-Service sshd -ErrorAction SilentlyContinue; & sc.exe delete sshd | Out-Null }
 throw 'Setup did not finish. Only the newly created service was removed; protected dedicated files remain for owner review. Existing services and settings were preserved.'
}
