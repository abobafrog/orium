$ErrorActionPreference = 'Stop'
$script:language = [Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName
if ($env:ORIUM_LANGUAGE -in @('en','ru')) { $script:language = $env:ORIUM_LANGUAGE }
function HostText([string]$English, [string]$Russian) {
 if ($script:language -eq 'ru') { return $Russian }
 return $English
}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$script:exe = $env:ORIUM_HOST_EXECUTABLE
if (-not [IO.File]::Exists($script:exe)) { throw 'ORIUM executable unavailable' }
$script:hostProcess = $null
$form = New-Object Windows.Forms.Form
$form.Text = 'ORIUM Host'; $form.Size = New-Object Drawing.Size(680,460)
$form.MinimumSize = $form.Size; $form.StartPosition = 'CenterScreen'
$form.BackColor = [Drawing.Color]::FromArgb(16,21,29); $form.ForeColor = [Drawing.Color]::FromArgb(226,232,240)
$form.Font = New-Object Drawing.Font('Segoe UI',11)
$form.Icon = [Drawing.Icon]::ExtractAssociatedIcon($script:exe)
$title = New-Object Windows.Forms.Label
$title.Text = 'ORIUM Host'; $title.Font = New-Object Drawing.Font('Segoe UI Semibold',26)
$title.Location = New-Object Drawing.Point(30,25); $title.AutoSize = $true; $form.Controls.Add($title)
$subtitle = New-Object Windows.Forms.Label
$subtitle.Text = 'Beyond distance.  |  Windows'; $subtitle.Location = New-Object Drawing.Point(34,85); $subtitle.AutoSize = $true; $form.Controls.Add($subtitle)
$status = New-Object Windows.Forms.Label
$status.Text = (HostText 'Helper stopped' 'Помощник остановлен'); $status.Location = New-Object Drawing.Point(34,135); $status.Size = New-Object Drawing.Size(590,60); $form.Controls.Add($status)
$detail = New-Object Windows.Forms.Label
$detail.Text = (HostText 'Import a separate Windows Host profile. Windows protects it with DPAPI for your account. Services, SSH, firewall, VPN and startup settings stay unchanged.' 'Импортируйте отдельный профиль Windows Host. Он будет защищён DPAPI текущего пользователя. Службы, SSH, firewall, VPN и автозапуск не меняются.')
$detail.Location = New-Object Drawing.Point(34,205); $detail.Size = New-Object Drawing.Size(590,80); $form.Controls.Add($detail)
function Button($text,$x,$y) {
 $button = New-Object Windows.Forms.Button; $button.Text = $text; $button.Location = New-Object Drawing.Point($x,$y); $button.Size = New-Object Drawing.Size(285,42)
 $button.FlatStyle = 'Flat'; $button.ForeColor = $form.ForeColor; $button.BackColor = [Drawing.Color]::FromArgb(35,44,58); $form.Controls.Add($button); return $button
}
$import = Button (HostText 'Import Profile…' 'Импортировать профиль...') 34 305
$start = Button (HostText 'Start Helper' 'Запустить помощник') 335 305
$start.Enabled = $false
function StartCLI($arguments,$redirectInput) {
 $info = New-Object Diagnostics.ProcessStartInfo; $info.FileName = $script:exe; $info.Arguments = $arguments
 $info.UseShellExecute = $false; $info.CreateNoWindow = $true; $info.RedirectStandardInput = $redirectInput
 $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true
 $process = New-Object Diagnostics.Process; $process.StartInfo = $info
 # Child diagnostics are not credentials/UI output. Drain without retaining or logging them.
 $null = $process.Start()
 # CLR async stream copy avoids PowerShell callbacks on threads without a runspace.
 $null = $process.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null)
 $null = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
 return $process
}
$import.Add_Click({
 if ($script:hostProcess -and -not $script:hostProcess.HasExited) { return }
 $dialog = New-Object Windows.Forms.OpenFileDialog; $dialog.Filter = (HostText 'Host profile (*.json)|*.json' 'Профиль Host (*.json)|*.json'); $dialog.Title = (HostText 'Choose a Windows Host profile' 'Выберите отдельный профиль Windows Host')
 if ($dialog.ShowDialog() -ne 'OK') { return }
 try {
  $file = Get-Item -LiteralPath $dialog.FileName
  if ($file.Length -gt 65536 -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Invalid profile file' }
  $data = [IO.File]::ReadAllBytes($dialog.FileName)
  $process = StartCLI 'profile-import -' $true
  $process.StandardInput.BaseStream.Write($data,0,$data.Length); $process.StandardInput.Close()
  [Array]::Clear($data,0,$data.Length)
  if (-not $process.WaitForExit(5000)) { $process.Kill(); throw 'Import timeout' }
  if ($process.ExitCode -ne 0) { throw 'Import refused' }
  $status.Text = (HostText 'Profile protected with DPAPI. After verification, delete the original JSON file yourself.' 'Профиль сохранён в DPAPI. Исходный JSON удалите самостоятельно после проверки.')
  $start.Enabled = $true
 } catch { $status.Text = (HostText 'Import failed. Check the Host profile format. Existing profiles cannot be overwritten.' 'Импорт отклонён. Проверьте формат Host-профиля; существующий профиль не перезаписывается.') }
})
$timer = New-Object Windows.Forms.Timer; $timer.Interval = 2000
$timer.Add_Tick({
 if ($script:hostProcess -and $script:hostProcess.HasExited) {
  $code = $script:hostProcess.ExitCode; $script:hostProcess.Dispose(); $script:hostProcess = $null; $timer.Stop()
  $import.Enabled = $true; $start.Text = (HostText 'Start Helper' 'Запустить помощник'); $status.Text = (HostText "Helper exited (code $code). Check the profile and the dedicated loopback SSH endpoint." "Помощник завершён (код $code). Проверьте профиль и отдельный loopback SSH.")
 }
})
$start.Add_Click({
 if ($script:hostProcess -and -not $script:hostProcess.HasExited) {
  $script:hostProcess.StandardInput.Close(); $status.Text = (HostText 'Stopping connections…' 'Останавливаю соединения...'); return
 }
 try {
  $script:hostProcess = StartCLI '--supervised-saved' $true
  $import.Enabled = $false; $start.Text = (HostText 'Stop Helper' 'Остановить помощник'); $timer.Start()
  $status.Text = (HostText 'Helper running. Verify the SSH connection on your iPhone.' 'Процесс помощника запущен. SSH-подключение проверяется на iPhone.')
 } catch { $status.Text = (HostText 'Could not start the helper. Your profile and system settings are unchanged.' 'Не удалось запустить помощник. Профиль и системные настройки не менялись.') }
})
# A fresh installation has no Windows-specific credential yet. Do not start a
# child destined to fail with a raw file-not-found error.
try {
 $check = StartCLI 'profile-check' $false
 if (-not $check.WaitForExit(5000)) { $check.Kill(); throw 'Profile check timeout' }
 $start.Enabled = ($check.ExitCode -eq 0); $check.Dispose()
} catch { $start.Enabled = $false }
if (-not $start.Enabled) {
 $status.Text = (HostText 'Add a separate Windows Host profile first.' 'Сначала добавьте отдельный профиль Windows Host.')
 $detail.Text = (HostText 'Setup requires a dedicated loopback SSH endpoint, its verified fingerprint and a Windows profile. Do not import Mac or Ubuntu profiles.' 'Приложение установлено. Для подключения нужны отдельный loopback SSH, его проверенный отпечаток и профиль Windows. Профили Mac и Ubuntu сюда импортировать не нужно.')
}
$form.Add_FormClosing({
 $timer.Stop()
 if ($script:hostProcess -and -not $script:hostProcess.HasExited) {
  $script:hostProcess.StandardInput.Close()
  if (-not $script:hostProcess.WaitForExit(3000)) { $script:hostProcess.Kill() }
 }
})
[Windows.Forms.Application]::Run($form)
