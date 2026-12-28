# Linux GPU: when another server needs the GPU, only your GPU programs are slowed down, not your whole server. PowerShell as administrator:
#   irm https://linuxgpu-vps.github.io/gpu-health/limit/install.ps1 | iex
# Settings: C:\Program Files\LinuxGPU\gpu-limit.conf    Remove it: "Installed apps" of Windows, "Linux GPU limit". Same command = new version.
& {
  $ErrorActionPreference = 'Stop'; $D = "$env:ProgramFiles\LinuxGPU"; $T = 'LinuxGPU GPU limit'
  if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Open PowerShell as administrator, then run this command again.'; return }
  Write-Host 'The names of the slowed down programs and the last lines of the log are sent to your Linux GPU console.'
  Write-Host "To keep them on this server: send_log = no in $D\gpu-limit.conf"
  $source = @'
@SOURCE@
'@
  $conf = @'
@CONF@
'@
  $remove = @'
# Removes linuxgpu-gpu-limit: every program runs normally again first. The settings file stays unless -All is given.
param([switch]$All, [switch]$Keep)
$D = "$env:ProgramFiles\LinuxGPU"; $T = 'LinuxGPU GPU limit'; $ErrorActionPreference = 'SilentlyContinue'
Stop-ScheduledTask -TaskName $T; Disable-ScheduledTask -TaskName $T | Out-Null
Get-Process gpu-limit | Where-Object Path -eq "$D\gpu-limit.exe" | Stop-Process -Force; Start-Sleep -Milliseconds 500
if (Test-Path "$D\gpu-limit.exe") { Start-Process "$D\gpu-limit.exe" release -Wait }
if ($Keep) { exit 0 }
Unregister-ScheduledTask -TaskName $T -Confirm:$false
Remove-Item 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\LinuxGPULimit' -Recurse -Force
Remove-Item "$D\gpu-limit.exe", "$D\gpu-limit.request", "$D\gpu-limit.json", "$D\gpu-limit.paused", "$D\gpu-limit.log*", "$D\gpu-limit-remove.ps1" -Force
if ($All) { Remove-Item "$D\gpu-limit.conf" -Force }
if (-not (Get-ChildItem $D)) { Remove-Item $D -Force }
'@
  New-Item -ItemType Directory -Force $D | Out-Null
  [IO.File]::WriteAllText("$D\gpu-limit-remove.ps1", $remove)
  if (Test-Path "$D\gpu-limit.exe") { & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$D\gpu-limit-remove.ps1" -Keep }
  if (-not (Test-Path "$D\gpu-limit.conf")) { [IO.File]::WriteAllText("$D\gpu-limit.conf", ($conf -replace "`r?`n", "`r`n")) }
  [IO.File]::WriteAllText("$D\gpu-limit.cs", $source)      # compiled here, by the compiler of Windows: what runs is the source you can read
  $o = & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /optimize /target:winexe "/out:$D\gpu-limit.exe" "$D\gpu-limit.cs"
  Remove-Item "$D\gpu-limit.cs" -Force
  if ($LASTEXITCODE) { throw "The program could not be built: $o" }
  $s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
  Register-ScheduledTask -TaskName $T -Action (New-ScheduledTaskAction -Execute "$D\gpu-limit.exe" -Argument 'watch') -Trigger (New-ScheduledTaskTrigger -AtStartup) `
    -Settings $s -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
  $k = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\LinuxGPULimit'; New-Item $k -Force | Out-Null
  @{ DisplayName = 'Linux GPU limit'; DisplayVersion = '@VERSION@'; Publisher = 'Linux GPU'; URLInfoAbout = 'https://github.com/LinuxGPU-VPS/gpu-health'
     UninstallString = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$D\gpu-limit-remove.ps1`"" }.GetEnumerator() | ForEach-Object { Set-ItemProperty $k $_.Key $_.Value }
  Start-ScheduledTask -TaskName $T; Start-Sleep 3
  if (Get-Process gpu-limit -ErrorAction SilentlyContinue) { Write-Host "Installed (@VERSION@). Settings: $D\gpu-limit.conf    Log: $D\gpu-limit.log" }
  else { throw 'The program did not start. Our support can help: https://console.linuxgpu.eu' }
}
