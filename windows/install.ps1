# Linux GPU: installs the GPU check program (GPU use per program), or replaces an older one. PowerShell as administrator:
#   irm https://linuxgpu-vps.github.io/gpu-health/windows/install.ps1 | iex
& {
  $ErrorActionPreference = 'Stop'; $D = 'C:\LinuxGPU'
  if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Open PowerShell as administrator, then run this command again.'; return }
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  $b = (New-Object Net.WebClient).DownloadData('https://linuxgpu-vps.github.io/gpu-health/windows/gpu-health.ps1')
  New-Item -ItemType Directory -Force $D | Out-Null
  [IO.File]::WriteAllBytes("$D\gpu-health.ps1", $b)
  Remove-Item "$D\gpu-programs.off" -Force -ErrorAction SilentlyContinue
  & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$D\gpu-health.ps1" -Mode install
}
