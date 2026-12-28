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
// Linux GPU: slows down only the program that uses too much GPU, instead of the whole server. Windows version of gpu-limit.py.
// Only on servers whose owner installs it (limit/install.ps1) or that are delivered with it. Files in C:\Program Files\LinuxGPU (administrators
// only): gpu-limit.request (written by the host through the QEMU agent), gpu-limit.json (read back by the host), gpu-limit.log, gpu-limit.conf.
// No request = no limit. Program names only: no arguments, titles or files. Settings, read again within a second: "enabled = no" = never slows
// anything down; "send_log = no" = names and log stay on the server, the host only sees the level and how many programs are slowed down.
// A program is paused for a part of every 100 ms (level 50 = it runs half of the time); nothing is closed.
// "watch" (scheduled task) starts "run" and, if it ever dies, lets the paused programs run again before starting it again.
using System; using System.Collections.Generic; using System.Diagnostics; using System.Globalization; using System.IO; using System.Linq;
using System.Runtime.InteropServices; using System.Text; using System.Text.RegularExpressions; using System.Threading;

static class GpuLimit {
  const string Version = "1.0.0", Dir = @"C:\Program Files\LinuxGPU\", Conf = Dir + "gpu-limit.conf", Req = Dir + "gpu-limit.request", Status = Dir + "gpu-limit.json", LogF = Dir + "gpu-limit.log", Paused = Dir + "gpu-limit.paused";
  const int ExpireS = 60, PeriodMs = 100, MinPct = 3;
  // the screen of the customer, the remote desktop and Windows itself
  static readonly Regex Keep = new Regex(@"^(System|Idle|Registry|csrss|smss|wininit|winlogon|services|lsass|svchost|dwm|explorer|LogonUI|fontdrvhost|sihost|ctfmon|rdpclip|WUDFHost|ShellHost|ShellExperienceHost|StartMenuExperienceHost|SearchHost|SearchApp|TextInputHost|ApplicationFrameHost|Taskmgr|LockApp|MsMpEng|qemu-ga|sshd|sunshine.*|gpu-limit)$", RegexOptions.IgnoreCase);
  [DllImport("ntdll.dll")] static extern int NtSuspendProcess(IntPtr h);
  [DllImport("ntdll.dll")] static extern int NtResumeProcess(IntPtr h);
  [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
  [DllImport("kernel32.dll")] static extern bool GetProcessTimes(IntPtr h, out long created, out long e, out long k, out long u);
  [DllImport("winmm.dll")] static extern uint timeBeginPeriod(uint ms);
  [DllImport("pdh.dll", CharSet = CharSet.Unicode)] static extern uint PdhOpenQueryW(string s, IntPtr u, out IntPtr q);
  [DllImport("pdh.dll", CharSet = CharSet.Unicode)] static extern uint PdhAddEnglishCounterW(IntPtr q, string path, IntPtr u, out IntPtr c);
  [DllImport("pdh.dll")] static extern uint PdhCollectQueryData(IntPtr q);
  [DllImport("pdh.dll", CharSet = CharSet.Unicode)] static extern uint PdhGetFormattedCounterArrayW(IntPtr c, uint fmt, ref uint size, out uint n, IntPtr buf);
  const uint Access = 0x0800 | 0x1000 | 0x00100000;   // suspend/resume, query limited, synchronize

  class Held { public IntPtr H; public string Name; public int Pid; public long Created; }
  static readonly Dictionary<int, Held> held = new Dictionary<int, Held>();
  static readonly List<string> events = new List<string>();
  static volatile int level = 100; static bool enabled = true, sendLog = true; static string state = "normal"; static long num = Unix(); static bool frozen;

  static long Unix() { return DateTimeOffset.UtcNow.ToUnixTimeSeconds(); }
  static string Clean(string s) { s = Regex.Replace(s, @"[^\w .()+-]", "_"); return s.Length > 40 ? s.Substring(0, 40) : s; }
  static string Json(string s) { return "\"" + s.Replace("\\", "\\\\").Replace("\"", "\\\"") + "\""; }
  static void Log(string text) {
    num++; events.Add("{\"n\":" + num + ",\"t\":" + Unix() + ",\"text\":" + Json(text) + "}"); if (events.Count > 20) events.RemoveAt(0);
    try { if (File.Exists(LogF) && new FileInfo(LogF).Length > 1000000) { File.Delete(LogF + ".1"); File.Move(LogF, LogF + ".1"); }
          File.AppendAllText(LogF, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss ") + text + "\r\n"); } catch (IOException) { } catch (UnauthorizedAccessException) { }
  }
  static void WriteStatus(long seq) {
    string names = sendLog ? string.Join(",", held.Values.Select(x => x.Name).Distinct().OrderBy(x => x).Take(10).Select(Json)) : "";
    try { File.WriteAllText(Status, "{\"v\":2,\"version\":" + Json(Version) + ",\"os\":\"windows\",\"ts\":" + Unix() + ",\"seq\":" + seq + ",\"level\":" + level + ",\"state\":" + Json(state) + ",\"off\":" + (enabled ? "false" : "true") +
      ",\"held\":" + held.Count + ",\"programs\":[" + names + "],\"events\":[" + (sendLog ? string.Join(",", events) : "") + "]}"); } catch (IOException) { } catch (UnauthorizedAccessException) { }
  }
  static bool Setting(string text, string key) {      // both are on without a file or a line
    var m = Regex.Match(text, @"(?mi)^\s*" + key + @"\s*=\s*([a-z0-9]+)"); return !m.Success || Regex.IsMatch(m.Groups[1].Value, "^(yes|on|true|1)$", RegexOptions.IgnoreCase);
  }
  static bool ReadSettings() {                         // true = changed
    string t = ""; try { t = File.ReadAllText(Conf); } catch (FileNotFoundException) { } catch (IOException) { return false; } catch (UnauthorizedAccessException) { return false; }
    bool e = Setting(t, "enabled"), l = Setting(t, "send_log"), changed = e != enabled || l != sendLog; enabled = e; sendLog = l; return changed;
  }
  static double Num(string s, string key, double def) {
    var m = Regex.Match(s, "\"" + key + "\"\\s*:\\s*(-?[0-9]+(?:\\.[0-9]+)?)"); double v;
    return m.Success && double.TryParse(m.Groups[1].Value, NumberStyles.Float, CultureInfo.InvariantCulture, out v) ? v : def;
  }

  // paused programs are written to a file first: "watch" can always let them run again
  static void SavePaused() { lock (held) File.WriteAllLines(Paused, held.Values.Select(x => x.Pid + " " + x.Created).ToArray()); }
  static void ResumeSaved() {
    if (!File.Exists(Paused)) return;
    foreach (var line in File.ReadAllLines(Paused)) {
      var w = line.Split(' '); int pid; long t, a, b, c, created; if (w.Length != 2 || !int.TryParse(w[0], out pid) || !long.TryParse(w[1], out created)) continue;
      IntPtr h = OpenProcess(Access, false, pid); if (h == IntPtr.Zero) continue;
      if (GetProcessTimes(h, out t, out a, out b, out c) && t == created) NtResumeProcess(h);
      CloseHandle(h);
    }
    File.Delete(Paused);
  }
  static void SetFrozen(bool on) {
    lock (held) { if (on == frozen) return; frozen = on; foreach (var x in held.Values) { if (on) NtSuspendProcess(x.H); else NtResumeProcess(x.H); } }
  }
  static bool Hold(int pid, string name) {
    IntPtr h = OpenProcess(Access, false, pid); if (h == IntPtr.Zero) return false;
    long t, a, b, c; if (!GetProcessTimes(h, out t, out a, out b, out c)) { CloseHandle(h); return false; }
    lock (held) { held[pid] = new Held { H = h, Name = name, Pid = pid, Created = t }; SavePaused(); if (frozen) NtSuspendProcess(h); }
    return true;
  }
  static void Release() {
    level = 100; SetFrozen(false);
    lock (held) { foreach (var x in held.Values) CloseHandle(x.H); held.Clear(); SavePaused(); }
  }
  static void Prune() { lock (held) foreach (var x in held.Values.Where(x => WaitForSingleObject(x.H, 0) == 0).ToList()) { CloseHandle(x.H); held.Remove(x.Pid); } }
  static void Pulse() {
    var w = Stopwatch.StartNew();
    while (true) {
      int l = level; if (l >= 100 || held.Count == 0) { SetFrozen(false); Thread.Sleep(100); continue; }
      SetFrozen(false); Thread.Sleep(Math.Max(1, PeriodMs * l / 100)); if (level < 100) SetFrozen(true); Thread.Sleep(Math.Max(1, PeriodMs - PeriodMs * l / 100));
    }
  }

  static IntPtr query, counter;
  // {pid: % of its busiest engine}. Windows also counts the time spent waiting for a turn: scaled to the use that the host measured.
  static Dictionary<int, double> Use(double host) {
    var r = new Dictionary<int, double>(); uint size = 0, n;
    if (PdhCollectQueryData(query) != 0) return r;
    PdhGetFormattedCounterArrayW(counter, 0x200, ref size, out n, IntPtr.Zero); if (size == 0) return r;
    IntPtr buf = Marshal.AllocHGlobal((int)size);
    try {
      if (PdhGetFormattedCounterArrayW(counter, 0x200, ref size, out n, buf) != 0) return r;
      for (int i = 0; i < n; i++) {                       // PDH_FMT_COUNTERVALUE_ITEM_W: name pointer, status, double
        IntPtr p = buf + i * 24; var m = Regex.Match(Marshal.PtrToStringUni(Marshal.ReadIntPtr(p)) ?? "", @"^pid_(\d+)_"); if (!m.Success) continue;
        int pid = int.Parse(m.Groups[1].Value); double v = BitConverter.Int64BitsToDouble(Marshal.ReadInt64(p + 16)), o;
        r.TryGetValue(pid, out o); if (v > o) r[pid] = v;
      }
    } finally { Marshal.FreeHGlobal(buf); }
    double sum = r.Values.Sum(); if (host > 0 && sum > host) foreach (var k in r.Keys.ToList()) r[k] *= host / sum;
    return r;
  }
  static string NameOf(int pid) { try { using (var p = Process.GetProcessById(pid)) return Clean(p.ProcessName); } catch (Exception) { return null; } }

  static void LogSettings() { Log("Settings: limit " + (enabled ? "on" : "off") + ", log " + (sendLog ? "sent to the console" : "kept on this server")); }

  static void Run() {
    timeBeginPeriod(1); Directory.CreateDirectory(Dir); ResumeSaved(); if (File.Exists(Req)) File.Delete(Req);
    PdhOpenQueryW(null, IntPtr.Zero, out query); PdhAddEnglishCounterW(query, @"\GPU Engine(*)\Utilization Percentage", IntPtr.Zero, out counter);
    new Thread(Pulse) { IsBackground = true, Priority = ThreadPriority.Highest }.Start();
    long seq = 0; string last = null; var fresh = Stopwatch.StartNew(); bool warm = false; if (ReadSettings()) LogSettings(); WriteStatus(0);
    while (true) {
      Thread.Sleep(1000);
      string s = null; try { s = File.ReadAllText(Req); } catch (IOException) { } catch (UnauthorizedAccessException) { }
      if (s != null && Num(s, "seq", -1) > 0 && Num(s, "level", -1) > 0 && Num(s, "target", -1) > 0 && s.TrimEnd().EndsWith("}")) last = s;   // half written: the one before still counts
      if (ReadSettings()) LogSettings();
      if (!enabled) {                                      // an old request must not count when it is switched on again
        if (level < 100 || held.Count > 0) Release();
        if (last != null) seq = (long)Num(last, "seq", 0);
        state = "off"; warm = false; last = null; if (File.Exists(Req)) try { File.Delete(Req); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        WriteStatus(0); continue;
      }
      if (state == "off") state = "normal";
      s = last; double target = s == null ? 100 : Math.Min(100, Math.Max(1, Num(s, "target", 100))), use = s == null ? 0 : Num(s, "use", 0);
      if (s != null && (long)Num(s, "seq", 0) != seq) {
        seq = (long)Num(s, "seq", 0); fresh.Restart();
        if (s.Contains("\"allowed\"")) { state = "above plan, allowed"; Log("GPU above the plan (" + use.ToString("0") + " % used, plan " + target.ToString("0") + " %): allowed for now, no other server needs it"); }
        else if (s.Contains("\"within\"")) { state = "normal"; Log("GPU use within the plan again"); }
        else if (s.Contains("\"needed\"")) { state = "normal"; Log("Another server needs the GPU now: back to the share of the plan"); }
      }
      bool alive = s != null && fresh.Elapsed.TotalSeconds < ExpireS; int want = alive ? Math.Min(100, Math.Max(1, (int)Num(s, "level", 100))) : 100;
      if (want >= 100) {
        if (level < 100) { Log("GPU limit ended, all programs run normally" + (alive ? "" : " (no news from the host)")); Release(); state = "normal"; }
        warm = false; WriteStatus(seq); continue;
      }
      var u = Use(use); if (!warm) { warm = true; continue; }          // the counter needs two reads
      Prune();
      double left = u.Where(x => !held.ContainsKey(x.Key) && x.Value >= MinPct).Sum(x => x.Value); bool any = held.Count > 0;
      foreach (var x in u.Where(x => !held.ContainsKey(x.Key) && x.Value >= MinPct).OrderByDescending(x => x.Value).ToList()) {
        if (left <= target && any) break;                              // what is left alone fits in the share of the plan
        string n = NameOf(x.Key); if (n == null || Keep.IsMatch(n)) continue;
        if (Hold(x.Key, n)) { any = true; left -= x.Value; }
      }
      if (want != level && held.Count > 0) {
        string what = string.Join(", ", held.Values.Select(x => x.Name).Distinct().OrderBy(x => x));
        Log(want < level ? "GPU shared and full, plan share " + target.ToString("0") + " %: " + what + " slowed down to " + want + " % of the time" : "GPU limit eased step by step: " + what + " allowed " + want + " % of the time");
        level = want; state = "slowed down";
      }
      WriteStatus(seq);
    }
  }
  static void Watch() {
    while (true) {
      ResumeSaved();
      using (var p = Process.Start(new ProcessStartInfo(Process.GetCurrentProcess().MainModule.FileName, "run") { UseShellExecute = false, CreateNoWindow = true })) {
        try { p.PriorityClass = ProcessPriorityClass.High; } catch (Exception) { }
        p.WaitForExit();
      }
      ResumeSaved(); Thread.Sleep(2000 + new Random().Next(1000));
    }
  }
  static void Main(string[] a) { if (a.Length > 0 && a[0] == "run") Run(); else if (a.Length > 0 && a[0] == "release") ResumeSaved(); else Watch(); }
}
'@
  $conf = @'
# Linux GPU: settings of linuxgpu-gpu-limit. Remove the # in front of a line to choose yourself; it counts within a second.

# When another server needs the shared GPU, only your GPU programs are slowed down; the rest of your server stays fast.
# no = this program never slows anything down. Our host then limits your whole server if it uses more GPU than its plan.
#enabled = yes

# Our host reads the last lines of the log and the names of the slowed down programs, to show them in your console. Names only: no files, no arguments.
# no = they stay on your server, in C:\Program Files\LinuxGPU\gpu-limit.log.
#send_log = yes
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
  @{ DisplayName = 'Linux GPU limit'; DisplayVersion = '1.0.0'; Publisher = 'Linux GPU'; URLInfoAbout = 'https://github.com/LinuxGPU-VPS/gpu-health'
     UninstallString = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$D\gpu-limit-remove.ps1`"" }.GetEnumerator() | ForEach-Object { Set-ItemProperty $k $_.Key $_.Value }
  Start-ScheduledTask -TaskName $T; Start-Sleep 3
  if (Get-Process gpu-limit -ErrorAction SilentlyContinue) { Write-Host "Installed (1.0.0). Settings: $D\gpu-limit.conf    Log: $D\gpu-limit.log" }
  else { throw 'The program did not start. Our support can help: https://console.linuxgpu.eu' }
}
