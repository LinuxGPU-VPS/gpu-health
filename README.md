# linuxgpu-gpu-health

The GPU check program of [Linux GPU](https://linuxgpu.eu/) servers (Linux and Windows, Intel GPU). This repository holds its source code and,
on GitHub Pages, the signed packages from which the servers update it.

**What it does, once a minute**

- It reads the state of the GPU (driver, hangs, video acceleration, load, free disk and memory) and writes it to a small file on the server.
  On virtual servers, the host reads this file to show the state of the GPU in the console and to warn our support.
- It can also write **which program uses how much of the GPU**, for the last 72 hours. This file **stays on your server**: nobody else reads it,
  unless you send it to our support.

It sends nothing over the network. It only downloads its own updates.

| | Linux | Windows |
|---|---|---|
| GPU use per program | `/var/log/linuxgpu-gpu-programs.csv` | `C:\LinuxGPU\gpu-programs.csv` |
| Switch it on | `sudo linuxgpu-gpu-health programs on` | delete `C:\LinuxGPU\gpu-programs.off` |
| Switch it off | `sudo linuxgpu-gpu-health programs off` | create the empty file `C:\LinuxGPU\gpu-programs.off` |
| Updates | Debian, Ubuntu: by itself, every day. Arch: `pacman -Syu` | a small window asks: *Update now* or *Later* |

New servers write this file from the start; on servers delivered earlier it is off until you switch it on. One measure per minute: a program that runs for
a few seconds only can be missed.

**Install it** on a server that does not have it (or has an older version):

- Linux (Debian, Ubuntu, Arch): `curl -fsSL https://linuxgpu-vps.github.io/gpu-health/install.sh | sudo sh`
- Windows, in PowerShell as administrator: `irm https://linuxgpu-vps.github.io/gpu-health/windows/install.ps1 | iex`

Both also switch on the file of GPU use per program.

**Signatures.** The packages and the repositories are signed with the key
`205E 3FE6 3405 8E1B 50A8 F9F4 D372 914A 0AB1 1366` ([linuxgpu.asc](https://linuxgpu-vps.github.io/gpu-health/linuxgpu.asc)); the Windows
version carries its own signature, checked before each update. The signing keys are not on GitHub.

**Remove it.** Debian, Ubuntu: `sudo apt remove linuxgpu-gpu-health`. Arch: `sudo pacman -R linuxgpu-gpu-health`.
Our support then no longer sees GPU failures of your server.

Questions: open a request in your [console](https://console.linuxgpu.eu/).
