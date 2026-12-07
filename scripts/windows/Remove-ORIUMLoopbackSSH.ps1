[CmdletBinding(SupportsShouldProcess=$true)]
param([switch]$Remove)
$ErrorActionPreference='Stop'
$expected='"C:\Program Files\ORIUM OpenSSH\10.4.0.0p1-Preview\OpenSSH-Win64\sshd.exe" -f "C:\ProgramData\ORIUM\SSH\sshd_config"'
$service=Get-CimInstance Win32_Service -Filter "Name='sshd'"
if (-not $service) {Write-Output 'Dedicated service is absent. No changes.';return}
if ($service.PathName -cne $expected) {throw 'Service command changed. Refusing to modify it.'}
if (-not $Remove) {Write-Output 'Review only: stop/remove only the matching ORIUM loopback SSH service. All keys/configs remain for owner review.';return}
if ($PSCmdlet.ShouldProcess('ORIUM dedicated loopback sshd','Stop and remove service')) {
 Stop-Service sshd
 & sc.exe delete sshd
 if ($LASTEXITCODE -ne 0) {throw 'Service removal failed.'}
 Write-Output 'Dedicated service removed. Files retained. No firewall, VPN, existing SSH configuration or credentials changed.'
}
