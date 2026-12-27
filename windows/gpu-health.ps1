# Linux GPU: health of the Intel GPU, seen from inside the Windows server.
# Scheduled task "LinuxGPU GPU health" (SYSTEM, every minute). Writes C:\LinuxGPU\gpu-health.json, which the host reads
# through the QEMU agent (virtual servers only) to show the state of the GPU in the console and to warn our support.
# Reads the state of the GPU only (Intel device, display driver events); sends nothing over the network.
# Once a day it downloads the latest version number from GitHub Pages (it sends nothing about this server). A new version is
# offered in a small window (Update now / Later) and installed only if it carries our signature.
#   ok    Intel GPU present and working
#   hang  GPU present, but the display driver stopped responding (TDR) in the last hour
#   dead  Intel GPU missing or in error (code 43...), or replaced by the Microsoft basic display
param([ValidateSet('check', 'install', 'update', 'notice')][string]$Mode = 'check')
$ErrorActionPreference = 'SilentlyContinue'
$LGVersion = '5.0.0'   # changed by the publishing script
$LGUrl = 'https://linuxgpu-vps.github.io/gpu-health/windows/gpu-health'
$LGKey = '<RSAKeyValue><Modulus>xMWWiWycfcqXLDv46wHxZSGcJP4QhyxV8wvJiDefO7kHzfHT1Qp2Q66UH3aLh040DMo7JAdEfBdK8V6XDhhvNzUl3rpVRrVyeXKOUjD8JQv8NMDOHv4uO81TspobKWzBRMXpHr3dXADGuaQyUHMgl8N9ls9K0Nh6OV/oczZ4D4TgvdI95bCtxrbUTdvX1F0HB3X1QyEY/BH3w4lawXr0EPfE/piTigoAJ+bcYrFpfG3gopvngN1YgR4qqmkQ4nmWa+JeAAR+WvGIdwFOT8uN7YxEsBoiRvogyGJ2zORpGzrc/Pw4wOzl3AT1BLHmyQyqMDNKhNo1YEcJubW6EwLM9FcK2W2CN5NwFtnCcQXfFIIHHg0LGtOdXBYVgC7BHqz663NkChVb4LlHmDCD5ne03wC7VO7VG/9BsGOctnwSBxg4Mh1ppeTVufZqB3f+AhIXnIGERtNIGGd539rRCZyM80h8mlee8qMCZRdq4PTC8QsdQ9wveB69JQdDHLxM7coV</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>'
$LGDir = 'C:\LinuxGPU'; $LGFile = "$LGDir\gpu-health.ps1"
if (Test-Path "$LGDir\update-url.txt") { $LGUrl = [IO.File]::ReadAllText("$LGDir\update-url.txt").Trim() }   # tests; the signature still decides
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
function Get-LgBytes($url) { $w = New-Object Net.WebClient; try { , $w.DownloadData($url) } finally { $w.Dispose() } }
function Get-LgVersion([byte[]]$b) {
  if ([Text.Encoding]::UTF8.GetString($b) -match "(?m)^\`$LGVersion = '(\d+\.\d+\.\d+)'") { [version]$Matches[1] } }
function Test-LgSignature([byte[]]$b, [byte[]]$sig) {
  try { $r = New-Object Security.Cryptography.RSACryptoServiceProvider; $r.PersistKeyInCsp = $false; $r.FromXmlString($LGKey)
        $r.VerifyData($b, 'SHA256', $sig) } catch { $false } }
function Test-LgLive { [bool](Get-Process | Where-Object { $_.ProcessName -match '^obs(64|32)?$|LIVE Studio|Streamlabs|Twitch Studio' }) }
function Write-LgLog($t) { [IO.File]::AppendAllText("$LGDir\update.log", (Get-Date -Format s) + " $t`r`n") }

if ($Mode -eq 'install') {   # scheduled tasks: every minute (SYSTEM), update (SYSTEM, on demand), window (signed-in administrator)
  $ErrorActionPreference = 'Stop'
  $act = { param($m) New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File $LGFile -Mode $m" }
  $trg = @((New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)), (New-ScheduledTaskTrigger -AtStartup))
  $set = { param($min) New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes $min) -MultipleInstances IgnoreNew }
  Register-ScheduledTask -TaskName 'LinuxGPU GPU health' -Action (& $act 'check') -Trigger $trg -Settings (& $set 2) -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
  Register-ScheduledTask -TaskName 'LinuxGPU update' -Action (& $act 'update') -Settings (& $set 5) -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
  Register-ScheduledTask -TaskName 'LinuxGPU update window' -Action (& $act 'notice') -Settings (& $set 20) -Force `
    -Principal (New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-544' -RunLevel Highest) | Out-Null
  # the program runs as SYSTEM: only administrators may change it
  icacls $LGFile /inheritance:r /grant '*S-1-5-18:F' '*S-1-5-32-544:F' '*S-1-5-32-545:RX' | Out-Null
  Start-ScheduledTask -TaskName 'LinuxGPU GPU health'
  "Linux GPU: GPU check $LGVersion installed. GPU use per program: $LGDir\gpu-programs.csv (last 72 hours, stays on this server)."
  exit 0
}
if ($Mode -eq 'update') {
  try {
    $b = Get-LgBytes "$LGUrl.ps1"; $sig = Get-LgBytes "$LGUrl.sig"; $v = Get-LgVersion $b
    if (-not (Test-LgSignature $b $sig)) { Write-LgLog "refused: wrong signature"; exit 1 }
    if (-not $v -or $v -le [version]$LGVersion) { Write-LgLog "refused: version $v is not newer than $LGVersion"; exit 1 }
    [IO.File]::WriteAllBytes("$LGFile.new", $b)
    [IO.File]::Replace("$LGFile.new", $LGFile, "$LGDir\gpu-health.previous.ps1")   # keeps the rights of the file
    Remove-Item "$LGDir\update.json" -Force
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $LGFile -Mode install | Out-Null
    Write-LgLog "updated from $LGVersion to $v"; exit 0
  } catch { Write-LgLog "failed: $_"; exit 1 }
}
if ($Mode -eq 'notice') {
  $u = Get-Content "$LGDir\update.json" -Raw | ConvertFrom-Json
  if (-not $u -or (Test-LgLive)) { exit 0 }
  $L = @{
    en = 'Linux GPU update', 'Version {0} of the Linux GPU check program is available. It takes a few seconds, without a restart.', 'Update now', 'Later', 'Updating...', 'Updated.', 'The update failed. We will ask again tomorrow.'
    fr = 'Mise à jour Linux GPU', 'La version {0} du programme de contrôle Linux GPU est disponible. Cela prend quelques secondes, sans redémarrage.', 'Mettre à jour', 'Plus tard', 'Mise à jour en cours...', 'Mise à jour terminée.', 'La mise à jour a échoué. Nous vous le redemanderons demain.'
    de = 'Linux GPU Update', 'Version {0} des Linux-GPU-Prüfprogramms ist verfügbar. Es dauert wenige Sekunden, ohne Neustart.', 'Jetzt aktualisieren', 'Später', 'Wird aktualisiert...', 'Aktualisiert.', 'Die Aktualisierung ist fehlgeschlagen. Wir fragen morgen erneut.'
    es = 'Actualización de Linux GPU', 'La versión {0} del programa de control de Linux GPU está disponible. Tarda unos segundos, sin reiniciar.', 'Actualizar ahora', 'Más tarde', 'Actualizando...', 'Actualizado.', 'La actualización ha fallado. Volveremos a preguntar mañana.'
    nl = 'Linux GPU-update', 'Versie {0} van het Linux GPU-controleprogramma is beschikbaar. Het duurt enkele seconden, zonder herstart.', 'Nu bijwerken', 'Later', 'Bezig met bijwerken...', 'Bijgewerkt.', 'De update is mislukt. We vragen het morgen opnieuw.'
    pt = 'Atualização Linux GPU', 'A versão {0} do programa de controlo Linux GPU está disponível. Demora alguns segundos, sem reiniciar.', 'Atualizar agora', 'Mais tarde', 'A atualizar...', 'Atualizado.', 'A atualização falhou. Voltaremos a perguntar amanhã.'
    pl = 'Aktualizacja Linux GPU', 'Dostępna jest wersja {0} programu kontrolnego Linux GPU. Potrwa to kilka sekund, bez ponownego uruchamiania.', 'Aktualizuj teraz', 'Później', 'Aktualizowanie...', 'Zaktualizowano.', 'Aktualizacja nie powiodła się. Zapytamy ponownie jutro.'
    fil = 'Update ng Linux GPU', 'Available na ang bersyon {0} ng Linux GPU check program. Ilang segundo lang ito, walang restart.', 'I-update ngayon', 'Mamaya', 'Ina-update...', 'Na-update na.', 'Hindi natuloy ang update. Magtatanong kami ulit bukas.'
    th = 'อัปเดต Linux GPU', 'โปรแกรมตรวจสอบ Linux GPU เวอร์ชัน {0} พร้อมใช้งานแล้ว ใช้เวลาไม่กี่วินาที ไม่ต้องรีสตาร์ท', 'อัปเดตเลย', 'ภายหลัง', 'กำลังอัปเดต...', 'อัปเดตแล้ว', 'อัปเดตไม่สำเร็จ เราจะถามอีกครั้งพรุ่งนี้'
    ar = 'تحديث Linux GPU', 'الإصدار {0} من برنامج فحص Linux GPU متاح. يستغرق بضع ثوانٍ دون إعادة تشغيل.', 'التحديث الآن', 'لاحقًا', 'جارٍ التحديث...', 'تم التحديث.', 'فشل التحديث. سنسألك مرة أخرى غدًا.'
  }
  $c = Get-UICulture; $T = $L[$c.TwoLetterISOLanguageName]; if (-not $T) { $T = $L['en'] }
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  [Windows.Forms.Application]::EnableVisualStyles()
  $f = New-Object Windows.Forms.Form -Property @{ Text = $T[0]; ClientSize = '400,130'; FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; MinimizeBox = $false
    StartPosition = 'Manual'; TopMost = $true; Font = (New-Object Drawing.Font 'Segoe UI', 9.5); BackColor = 'White' }
  if ($c.TextInfo.IsRightToLeft) { $f.RightToLeft = 'Yes'; $f.RightToLeftLayout = $true }
  $a = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea; $f.Location = New-Object Drawing.Point ($a.Right - $f.Width - 16), ($a.Bottom - $f.Height - 16)
  $t1 = New-Object Windows.Forms.Label -Property @{ Text = ($T[1] -f $u.version); Location = '16,14'; Size = '368,60' }
  $ok = New-Object Windows.Forms.Button -Property @{ Text = $T[2]; Location = '94,86'; Size = '170,30' }
  $no = New-Object Windows.Forms.Button -Property @{ Text = $T[3]; Location = '274,86'; Size = '110,30' }
  $script:left = 600; $script:until = $null
  $tm = New-Object Windows.Forms.Timer -Property @{ Interval = 1000 }
  $tm.Add_Tick({ $script:left--
    if ($script:until) {
      if (-not (Test-Path "$LGDir\update.json")) { $t1.Text = $T[5]; $script:until = $null; $script:left = 4 }
      elseif ((Get-Date) -gt $script:until) { $t1.Text = $T[6]; $script:until = $null; $script:left = 8 } }
    elseif ($script:left -le 0) { $f.Close() } })
  $ok.Add_Click({ $ok.Enabled = $no.Enabled = $false; $t1.Text = $T[4]; $script:until = (Get-Date).AddSeconds(90); Start-ScheduledTask -TaskName 'LinuxGPU update' })
  $no.Add_Click({ $f.Close() })
  $f.Controls.AddRange(@($t1, $ok, $no)); $tm.Start(); [void]$f.ShowDialog()
  exit 0
}
$now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$dev = Get-PnpDevice -Class Display -PresentOnly | Where-Object FriendlyName -match 'Intel' | Select-Object -First 1
$problem = $null
if ($dev) { $problem = (Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode').Data }
# Display driver events: 4101 (TDR: driver stopped, then recovered), 4116/4117/4118 (driver failures)
$ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Display'; StartTime = (Get-Date).AddHours(-1) } |
        Where-Object { $_.Id -in 4101, 4116, 4117, 4118 })
$reasons = @()
if (-not $dev) { $reasons += 'no Intel GPU device' }
elseif ($dev.Status -ne 'OK') { $reasons += "Intel GPU status $($dev.Status) (problem code $problem)" }
if ($ev.Count) { $reasons += "$($ev.Count) display driver reset(s) in the last hour" }
$status = if (-not $dev -or $dev.Status -ne 'OK') { 'dead' } elseif ($ev.Count) { 'hang' } else { 'ok' }
$last = $null
if ($ev.Count) {
  $e = $ev | Sort-Object TimeCreated | Select-Object -Last 1
  $last = @{ ts = [DateTimeOffset]::new($e.TimeCreated.ToUniversalTime()).ToUnixTimeSeconds(); msg = "event $($e.Id)" }
}
$drv = if ($dev) { (Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName 'DEVPKEY_Device_DriverVersion').Data } else { $null }
# GPU load, disk C:, memory. The GPU load is the one of the INTEL adapter only, engine by engine (like the Task Manager):
# adding up all adapters (basic display, Remote Desktop) and both "3D" engines gave 98-100 % for an idle GPU.
# The Intel adapter is found by its LUID (DXGI, vendor id 0x8086); the load is measured over 2 s.
function Get-IntelLuids {
  if (-not ('LgDxgi' -as [type])) {
    Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices; using System.Collections.Generic;
[ComImport, Guid("770aae78-f26f-4dba-a829-253c83d1b387"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IDXGIFactory1 { void _a(); void _b(); void _c(); void _d(); void _e(); void _f(); void _g(); void _h(); void _i();
  [PreserveSig] int EnumAdapters1(uint i, out IDXGIAdapter1 a); }
[ComImport, Guid("29038f61-3839-4626-91fd-086879011a05"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IDXGIAdapter1 { void _a(); void _b(); void _c(); void _d(); void _e(); void _f(); void _g();
  [PreserveSig] int GetDesc1(out DESC1 d); }
[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
struct DESC1 { [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Desc; public uint Vendor, Device, SubSys, Rev;
  public UIntPtr Vid, Sys, Shared; public uint LuidLow; public int LuidHigh; public uint Flags; }
public static class LgDxgi {
  [DllImport("dxgi.dll")] static extern int CreateDXGIFactory1(ref Guid g, out IDXGIFactory1 f);
  public static List<string> IntelLuids() {
    var r = new List<string>(); var g = new Guid("770aae78-f26f-4dba-a829-253c83d1b387"); IDXGIFactory1 f;
    if (CreateDXGIFactory1(ref g, out f) != 0) return r;
    for (uint i = 0; ; i++) { IDXGIAdapter1 a; if (f.EnumAdapters1(i, out a) != 0) break; DESC1 d;
      if (a.GetDesc1(out d) == 0 && d.Vendor == 0x8086) r.Add(String.Format("luid_0x{0:x8}_0x{1:x8}", d.LuidHigh, d.LuidLow)); }
    return r; } }
'@
  }
  [LgDxgi]::IntelLuids()
}
$busy = $null
$engines = $null
$byProg = @{}   # v5: GPU use per process id and engine
try {
  $luids = @(Get-IntelLuids)
  $samples = (Get-Counter '\GPU Engine(*)\Utilization Percentage' -SampleInterval 2 -MaxSamples 2 -ErrorAction Stop)
  $s = $samples[-1].CounterSamples
  $byEng = @{}; $byType = @{}
  foreach ($c in $s) {
    if ($c.InstanceName -match 'pid_(?<p>\d+)_(luid_0x[0-9a-f]+_0x[0-9a-f]+)_phys_(\d+)_eng_(\d+)_engtype_(.+)$') {
      if ($luids.Count -and $luids -notcontains $Matches[1]) { continue }   # another adapter (basic display, Remote Desktop...)
      $k = "$($Matches[1])|$($Matches[2])|$($Matches[3])"
      $byEng[$k] = [double]$byEng[$k] + $c.CookedValue                      # one engine: sum of its processes
      $t = $Matches[4]
      if ($c.CookedValue -gt 0) { $q = "$($Matches['p'])|$t"; $byProg[$q] = [math]::Max([double]$byProg[$q], $c.CookedValue) }
      $byType[$t] = [math]::Max([double]$byType[$t], [double]$byEng[$k])      # one type: its busiest engine
    }
  }
  if ($byEng.Count) { $busy = [math]::Round([math]::Min(100, ($byEng.Values | Measure-Object -Maximum).Maximum), 1) }
  # load per engine type (3D, VideoEncode, VideoDecode, Copy, Compute...)
  $engines = [ordered]@{}
  foreach ($k in ($byType.Keys | Sort-Object)) { $engines[$k] = [math]::Round([math]::Min(100, $byType[$k]), 1) }
} catch { }
$disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"
$os = Get-CimInstance Win32_OperatingSystem
$o = [ordered]@{ v = 5; agent = $LGVersion; os = 'windows'; engines = $engines; ts = $now; status = $status; reasons = $reasons; driver = $drv;
                 device = $(if ($dev) { $dev.FriendlyName } else { $null }); problem_code = $problem;
                 hangs_1h = $ev.Count; last_hang = $last; gpu_busy = $busy;
                 disk_used_pct = $(if ($disk) { [math]::Round(100 * ($disk.Size - $disk.FreeSpace) / $disk.Size, 1) } else { $null });
                 disk_free_gb = $(if ($disk) { [math]::Round($disk.FreeSpace / 1e9, 1) } else { $null });
                 mem_avail_pct = [math]::Round(100 * $os.FreePhysicalMemory / $os.TotalVisibleMemorySize, 1); oom_1h = 0 }
New-Item -ItemType Directory -Force C:\LinuxGPU | Out-Null
$json = $o | ConvertTo-Json -Compress -Depth 4
[IO.File]::WriteAllText('C:\LinuxGPU\gpu-health.json.tmp', $json)
Move-Item -Force C:\LinuxGPU\gpu-health.json.tmp C:\LinuxGPU\gpu-health.json
# v5 (27/12/2026): GPU use per program over the last 72 hours, one measure (2 s) per minute, in a text file that STAYS in
# this server: the host never reads it, the customer sends it to our support if they want to. Program names only, never
# arguments, window titles or files. To turn it off: create the empty file C:\LinuxGPU\gpu-programs.off
$pf = 'C:\LinuxGPU\gpu-programs.csv'
$keepH = 72; $maxB = 7000000; $head = 'time,program,gpu_percent,engines'
if ($byProg.Count -and -not (Test-Path C:\LinuxGPU\gpu-programs.off)) {
  try {
    $ci = [Globalization.CultureInfo]::InvariantCulture
    $names = @{}; Get-Process | ForEach-Object { $names["$($_.Id)"] = $_.ProcessName }
    $use = @{}
    foreach ($q in $byProg.Keys) {
      $id, $t = $q -split '\|', 2
      $n = if ($names[$id]) { $names[$id] -replace '[^\w .()+-]', '_' } else { "pid $id" }
      if (-not $use[$n]) { $use[$n] = @{} }
      $use[$n][$t] = [math]::Min(100, [double]$use[$n][$t] + $byProg[$q])
    }
    $stamp = (Get-Date).ToString("yyyy-MM-dd'T'HH:mmzzz", $ci)
    $lines = $use.GetEnumerator() | ForEach-Object {
      $top = ($_.Value.Values | Measure-Object -Maximum).Maximum
      if ($top -ge 0.5) {
        $e = ($_.Value.GetEnumerator() | Where-Object Value -ge 0.5 | Sort-Object Value -Descending |
              ForEach-Object { $_.Key + ' ' + $_.Value.ToString('0.0', $ci) }) -join ' / '
        [pscustomobject]@{ top = $top; line = "$stamp,$($_.Key),$($top.ToString('0.0', $ci)),$e" }
      }
    } | Sort-Object top -Descending | Select-Object -First 12 | ForEach-Object line
    if ($lines) {
      if (-not (Test-Path $pf)) { [IO.File]::WriteAllText($pf, "$head`r`n") }
      [IO.File]::AppendAllText($pf, (@($lines) -join "`r`n") + "`r`n")
    }
    # older than 72 h or too big: rewrite the file, at most once per hour
    # not ReadLines + Select -First: it leaves the file open, and the rewrite below then fails without a word (2026-12-27)
    $r = New-Object IO.StreamReader $pf; try { [void]$r.ReadLine(); $first = $r.ReadLine() } finally { $r.Dispose() }
    $limit = (Get-Date).AddHours(-$keepH).ToString("yyyy-MM-dd'T'HH:mm", $ci)
    $soft = (Get-Date).AddHours(-$keepH - 1).ToString("yyyy-MM-dd'T'HH:mm", $ci)
    $size = (Get-Item $pf).Length
    if ($first -and ($size -gt $maxB -or [string]::CompareOrdinal($first, $soft) -lt 0)) {
      $all = @([IO.File]::ReadAllLines($pf) | Select-Object -Skip 1 | Where-Object { [string]::CompareOrdinal($_, $limit) -ge 0 })
      if ($size -gt $maxB) { $all = @($all | Select-Object -Last ([int]($all.Count * 0.75 * [math]::Min(1, $maxB / $size)))) }
      [IO.File]::WriteAllLines("$pf.tmp", [string[]](@($head) + $all))
      Move-Item -Force "$pf.tmp" $pf
    }
  } catch { }
}

# New version? One download a day (the version number only), then at most one window a day, never during
# a live (OBS, TikTok LIVE Studio...). Servers that cannot reach it simply keep their version.
try {
  $st = "$LGDir\update-check.txt"
  if (-not (Test-Path $st) -or ((Get-Date) - (Get-Item $st).LastWriteTime).TotalHours -ge 24) {
    [IO.File]::WriteAllText($st, 'last check: see the date of this file')
    $v = [Text.Encoding]::ASCII.GetString((Get-LgBytes "$LGUrl.version")).Trim()
    if ($v -match '^\d+\.\d+\.\d+$' -and [version]$v -gt [version]$LGVersion) { [IO.File]::WriteAllText("$LGDir\update.json", "{`"version`":`"$v`"}") }
    else { Remove-Item "$LGDir\update.json" -Force }
  }
  $asked = "$LGDir\update-asked.txt"
  if ((Test-Path "$LGDir\update.json") -and (-not (Test-Path $asked) -or ((Get-Date) - (Get-Item $asked).LastWriteTime).TotalHours -ge 24) `
      -and (Get-Process explorer) -and -not (Test-LgLive)) {
    [IO.File]::WriteAllText($asked, 'last window shown: see the date of this file')
    Start-ScheduledTask -TaskName 'LinuxGPU update window'
  }
} catch { }
