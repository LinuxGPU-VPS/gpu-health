#!/usr/bin/env python3
"""Linux GPU: health of the Intel GPU, seen from inside the server.

Started every minute by linuxgpu-gpu-health.timer. Writes /run/linuxgpu-gpu-health.json, which the host reads through the
QEMU agent (virtual servers only) to show the state of the GPU in the console and to warn our support. It reads the state
of the GPU, never files or traffic, and sends nothing over the network.
v4: on a new GPU hang, a short summary of the GPU error state is attached to the hang (engine, guilty context, ESR/IPEHR,
or the xe devcoredump reason) plus, for the process named by the kernel, only which GPU APIs it has loaded (Vulkan / GL),
its Chromium GPU flags (--type, --use-angle, --use-gl) and whether ANV_SPARSE / ANV_DEBUG are set.
Never the dump itself, buffers, URLs, other command-line arguments or other environment variables.
v5: GPU use per program, minute by minute, over the last 72 hours, in PROGRAMS: a text file that STAYS in the server (the
host never reads it; the customer sends it to our support if they want to). Program names only, never arguments, window
titles or files. Written only if PROGRAMS_ON exists: sudo linuxgpu-gpu-health programs on|off.

Status:
  ok    GPU present and usable
  hang  GPU present, but one or more GPU hangs / resets in the last hour (often only the faulty program is affected)
  dead  no usable GPU (no /dev/dri/renderD128, GPU "wedged", or VAAPI fails)
"""
import glob
import json
import os
import re
import subprocess
import sys
import time

OUT = "/run/linuxgpu-gpu-health.json"
STATE = "/var/lib/linuxgpu-gpu-health/state.json"
RENDER = "/dev/dri/renderD128"
HANG_RX = re.compile(r"GPU HANG|stopped heartbeat|Resetting (chip|rcs|vcs|vecs|bcs|ccs)|"
                     r"TLB invalidation .*timed out|GuC .*fail|Engine reset failed", re.I)
WEDGED_RX = re.compile(r"wedged", re.I)
VAAPI_EVERY = 600  # s
OOM_RX = re.compile(r"Out of memory|oom-kill|invoked oom-killer", re.I)
BOOT_ID = "/proc/sys/kernel/random/boot_id"
PROGRAMS = "/var/log/linuxgpu-gpu-programs.csv"
PROGRAMS_ON = "/etc/linuxgpu/gpu-programs.enabled"
PROGRAMS_HEAD = "time,program,gpu_percent,engines\n"
PROGRAMS_KEEP_S = 72 * 3600
PROGRAMS_MAX = 7_000_000   # bytes, whatever happens (12 programs every minute for 72 h: 5 MB)
PROGRAMS_MIN_PCT = 0.5     # below: not written
PROGRAMS_TOP = 12          # programs per minute at most


def load_state():
    try:
        return json.load(open(STATE))
    except (OSError, ValueError):
        return {}


def save(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f)
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)


def kernel_events(st):
    """New GPU lines of the kernel log since the last run (journald cursor)."""
    cmd = ["journalctl", "-k", "-o", "short-unix", "--no-pager", "--show-cursor"]
    cmd += ["--after-cursor", st["cursor"]] if st.get("cursor") else ["-b"]
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.TimeoutExpired):
        return [], False
    hangs, wedged = [], False
    st["oom_new"] = []
    for line in out.splitlines():
        if line.startswith("-- cursor: "):
            st["cursor"] = line[len("-- cursor: "):]
            continue
        if OOM_RX.search(line):
            try:
                st["oom_new"].append(int(float(line.split()[0])))
            except (ValueError, IndexError):
                pass
        if not re.search(r"i915|xe |\bdrm\b|\bGuC\b", line):
            continue
        try:
            ts = int(float(line.split()[0]))
        except (ValueError, IndexError):
            ts = int(time.time())
        if HANG_RX.search(line):
            if hangs and ts - hangs[-1]["ts"] <= 5:   # several kernel lines for one hang
                continue
            hangs.append({"ts": ts, "msg": line.split(" ", 2)[-1][:200]})
        if WEDGED_RX.search(line):
            wedged = True
    return hangs, wedged


ERROR_FILES = ("/sys/class/drm/card*/error", "/sys/class/devcoredump/devcd*/data")
ERROR_MAX = 4 << 20   # bytes read from an error dump
ERROR_KEEP_RX = re.compile(r"^(GPU HANG|Active process|Reason:|Process:|PID:|Comm:|\s*(ESR|IPEHR|ACTHD):|\s*IDLE\?)"
                           r"|context: .*guilty 1|^\s*\S+ command stream:|^\s*(hung|guilty)\b", re.I)
PID_RX = re.compile(r"in (\S+) \[(\d+)\]")
VERSION = "5.0.4"      # changed by the publishing script
# Process details (GPU libraries, Chromium GPU flags, ANV variables) only once the terms version of 28/12/2026 is in
# force for every client: 28/01/2027 00:00 Paris. Before that date only the GPU error state is summarised.
PROCESS_INFO_FROM = 1801090800


def error_summary():
    """Summary of the first GPU error dump found, then clear it (i915 keeps only the first error until cleared)."""
    for pattern in ERROR_FILES:
        for f in sorted(glob.glob(pattern)):
            try:
                with open(f, "rb") as fh:
                    raw = fh.read(ERROR_MAX).decode("utf-8", "replace")
            except OSError:
                continue
            if not raw.strip() or raw.startswith("No error state collected"):
                continue
            keep, engine = [], None
            for line in raw.splitlines():
                if re.match(r"^\s*\S+ command stream:", line):
                    engine = line.strip()
                    continue
                if ERROR_KEEP_RX.search(line):
                    if engine and re.search(r"ESR|IPEHR|ACTHD|IDLE\?|guilty|hung", line, re.I):
                        line = engine.split()[0] + " " + line.strip()
                    keep.append(line.strip()[:140])
                if len(keep) >= 14:
                    break
            try:
                with open(f, "w") as fh:   # writing clears the dump, so the next hang is captured
                    fh.write("1")
            except OSError:
                pass
            return {"source": f.split("/")[-2] if "devcd" in f else "i915-error", "lines": keep}
    return None


def process_gpu_info(msg):
    """For the process named in the kernel line: loaded GPU APIs, Chromium GPU flags, ANV sparse variables only."""
    m = PID_RX.search(msg or "")
    if not m:
        return None
    pid = m.group(2)
    info = {"comm": m.group(1)[:32], "alive": os.path.isdir(f"/proc/{pid}")}
    if not info["alive"] or time.time() < PROCESS_INFO_FROM:
        return info
    try:
        maps = open(f"/proc/{pid}/maps").read()
        apis = []
        if "libvulkan_intel" in maps:
            apis.append("vulkan-anv")
        if re.search(r"iris_dri|libgallium|crocus_dri", maps):
            apis.append("gl-mesa")
        if "libGLESv2" in maps or "libEGL" in maps:
            apis.append("angle/egl")
        info["apis"] = apis
    except OSError:
        pass
    try:
        args = open(f"/proc/{pid}/cmdline", "rb").read().decode("utf-8", "replace").split("\0")
        flags = [a for a in args if re.match(r"--(type|use-angle|use-gl|use-vulkan)=", a)]
        flags += [f"--enable-features has {k}" for k in ("Vulkan", "WebGPU")
                  if any(a.startswith("--enable-features=") and k in a for a in args)]
        info["flags"] = flags[:6]
    except OSError:
        pass
    try:
        env = open(f"/proc/{pid}/environ", "rb").read().decode("utf-8", "replace").split("\0")
        info["env"] = {k: next((e.split("=", 1)[1][:30] for e in env if e.startswith(k + "=")), None)
                       for k in ("ANV_SPARSE", "ANV_DEBUG")}
    except OSError:
        pass
    return info


def gpu_busy(st, now_ns):
    """GPU load (%) from /proc/*/fdinfo (engine time of each DRM client, drm-engine-*) since the last run: highest engine
    class (render, video, copy, compute). None on the first run."""
    totals, clients, names = {}, {}, {}
    seen = set()
    # highest pid first: a DRM client shared by two processes (display server -> application) belongs to the application
    for fd in sorted(glob.glob("/proc/[0-9]*/fdinfo/*"), key=lambda f: -int(f.split("/")[2])):
        try:
            txt = open(fd).read()
        except OSError:
            continue
        if "drm-client-id" not in txt:
            continue
        cid = re.search(r"drm-client-id:\s*(\d+)", txt)
        if not cid or cid.group(1) in seen:
            continue
        seen.add(cid.group(1))
        used = {}
        for eng, ns in re.findall(r"drm-engine-([a-z-]+):\s*(\d+) ns", txt):
            totals[eng] = totals.get(eng, 0) + int(ns)
            if int(ns):
                used[eng] = int(ns)
        if used:
            clients[cid.group(1)] = used
            try:
                names[cid.group(1)] = open(f"/proc/{fd.split('/')[2]}/comm").read().strip()
            except OSError:
                names[cid.group(1)] = "?"
    prev, prev_t = st.get("eng") or {}, st.get("eng_t")
    prev_clients = st.get("clients")
    st["eng"], st["eng_t"], st["clients"] = totals, now_ns, clients
    if not prev_t or now_ns <= prev_t:
        return None
    dt = now_ns - prev_t
    # load per engine class (render, video, video-enhance, copy, compute), kept next to the highest one
    st["engines"] = {e: round(min(100.0, max(0, totals.get(e, 0) - prev.get(e, 0)) / dt * 100), 1) for e in totals}
    if prev_clients is not None:
        st["programs"] = program_use(clients, names, prev_clients, dt)
    busy = list(st["engines"].values())
    return round(max(busy), 1) if busy else 0.0


def program_use(clients, names, prev, dt):
    """{program: {engine: % of the interval}} from the engine time of each DRM client since the last run."""
    out = {}
    for cid, used in clients.items():
        for eng, ns in used.items():
            d = ns - (prev.get(cid) or {}).get(eng, 0)
            if d > 0:
                e = out.setdefault(names.get(cid) or "?", {})
                e[eng] = e.get(eng, 0) + d
    return {n: {k: round(min(100.0, 100 * v / dt), 1) for k, v in e.items()} for n, e in out.items()}


def write_programs(programs, now):
    """Append one line per program to PROGRAMS, then drop what is older than 72 h (at most one rewrite per hour)."""
    lines = []
    stamp = time.strftime("%Y-%m-%dT%H:%M%z", time.localtime(now))
    for name, eng in sorted(programs.items(), key=lambda x: -max(x[1].values(), default=0))[:PROGRAMS_TOP]:
        top = max(eng.values(), default=0)
        if top >= PROGRAMS_MIN_PCT:
            name = re.sub(r"[^\w .()+-]", "_", name)[:40].lstrip("+-") or "_"
            lines.append(f"{stamp},{name},{top}," + " / ".join(
                f"{k} {v}" for k, v in sorted(eng.items(), key=lambda x: -x[1]) if v >= PROGRAMS_MIN_PCT) + "\n")
    if lines:
        new = not os.path.exists(PROGRAMS)
        with open(PROGRAMS, "a", encoding="utf-8") as f:
            f.write((PROGRAMS_HEAD if new else "") + "".join(lines))
        if new:
            os.chmod(PROGRAMS, 0o644)
    try:
        with open(PROGRAMS, encoding="utf-8", errors="replace") as f:
            f.readline()
            first = line_time(f.readline())
        size = os.path.getsize(PROGRAMS)
    except OSError:
        return
    if size <= PROGRAMS_MAX and (first is None or first > now - PROGRAMS_KEEP_S - 3600):
        return
    with open(PROGRAMS, encoding="utf-8", errors="replace") as f:
        keep = [x for x in f.readlines()[1:] if (line_time(x) or 0) > now - PROGRAMS_KEEP_S]
    total = sum(map(len, keep))
    while keep and total > PROGRAMS_MAX * 3 // 4:
        total -= len(keep.pop(0))
    tmp = PROGRAMS + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(PROGRAMS_HEAD + "".join(keep))
    os.chmod(tmp, 0o644)
    os.replace(tmp, PROGRAMS)


def line_time(line):
    try:
        return time.mktime(time.strptime(line[:16], "%Y-%m-%dT%H:%M"))   # local time, one hour off at most (DST)
    except ValueError:
        return None


def disk_mem(st, oom_new):
    import shutil
    du = shutil.disk_usage("/")
    mi = {}
    try:
        for line in open("/proc/meminfo"):
            k, v = line.split(":", 1)
            mi[k] = int(v.split()[0])
    except OSError:
        pass
    now = int(time.time())
    st["ooms"] = [t for t in st.get("ooms", []) + oom_new if now - t < 3600][-50:]
    return {"disk_used_pct": round(100 * du.used / du.total, 1), "disk_free_gb": round(du.free / 1e9, 1),
            "mem_avail_pct": round(100 * mi.get("MemAvailable", 0) / max(1, mi.get("MemTotal", 1)), 1),
            "swap_used_pct": round(100 * (mi.get("SwapTotal", 0) - mi.get("SwapFree", 0)) / mi["SwapTotal"], 1)
                             if mi.get("SwapTotal") else None,
            "oom_1h": len(st["ooms"])}


def debugfs_wedged():
    for f in glob.glob("/sys/kernel/debug/dri/*/i915_wedged"):
        try:
            if open(f).read().strip() not in ("0", ""):
                return True
        except OSError:
            pass
    return False


def vaapi_ok(st, now):
    if not os.path.exists("/usr/bin/vainfo"):
        return None
    if now - st.get("vaapi_ts", 0) < VAAPI_EVERY and "vaapi_ok" in st:
        return st["vaapi_ok"]
    try:
        r = subprocess.run(["vainfo", "--display", "drm", "--device", RENDER], capture_output=True, text=True, timeout=30)
        ok = r.returncode == 0 and "VAEntrypoint" in r.stdout
    except (OSError, subprocess.TimeoutExpired):
        ok = False
    st["vaapi_ts"], st["vaapi_ok"] = now, ok
    return ok


def module_version(mod):
    """Version of the GPU driver: i915-sriov-dkms (dkms) for the running kernel, else /sys/module/<mod>/version, else None
    (driver of the kernel itself)."""
    rel = os.uname().release   # [0-9]*: dkms also keeps an "original_module" folder there
    for d in sorted(glob.glob("/var/lib/dkms/i915-sriov-dkms/[0-9]*/" + rel), reverse=True):
        return "i915-sriov-dkms " + d.split("/")[-2]
    try:
        return open(f"/sys/module/{mod}/version").read().strip() or None
    except OSError:
        return None


def main():
    now = int(time.time())
    st = load_state()
    boot = open(BOOT_ID).read().strip()
    if st.get("boot_id") != boot:
        st = {"boot_id": boot}  # new boot
    hangs, wedged_log = kernel_events(st)
    if hangs:   # v4: details of the newest hang (error dump read once, then cleared)
        try:
            hangs[-1]["detail"] = {"error": error_summary(), "process": process_gpu_info(
                next((h["msg"] for h in reversed(hangs) if PID_RX.search(h["msg"])), hangs[-1]["msg"]))}
        except Exception as ex:   # never let the details break the health report
            hangs[-1]["detail"] = {"error": None, "failed": str(ex)[:100]}
    st["hangs"] = [h for h in st.get("hangs", []) + hangs if now - h["ts"] < 3600][-50:]
    if wedged_log:
        st["wedged_log"] = True
    render = os.path.exists(RENDER)
    driver = None
    if render:
        drv = "/sys/class/drm/renderD128/device/driver"
        driver = os.path.basename(os.path.realpath(drv)) if os.path.exists(drv) else None
    driver_version = module_version(driver) if driver else None
    wedged = debugfs_wedged() or st.get("wedged_log", False)
    vaapi = vaapi_ok(st, now) if render else False
    if not render or wedged or vaapi is False:
        status = "dead"
    elif st["hangs"]:
        status = "hang"
    else:
        status = "ok"
    reasons = []
    if not render:
        reasons.append("no render node")
    if wedged:
        reasons.append("GPU wedged")
    if render and vaapi is False:
        reasons.append("VAAPI failed")
    if st["hangs"]:
        reasons.append(f"{len(st['hangs'])} GPU hang(s) in the last hour")
    st.pop("engines", None)
    st.pop("programs", None)
    busy = gpu_busy(st, time.monotonic_ns())
    engines = st.pop("engines", None)
    programs = st.pop("programs", None)
    if programs and os.path.exists(PROGRAMS_ON):   # stays in the VM: never added to OUT, which the host reads
        try:
            write_programs(programs, now)
        except OSError:
            pass
    res = disk_mem(st, st.pop("oom_new", []))
    save(STATE, st)
    save(OUT, {"v": 5, "agent": VERSION, "os": "linux", "engines": engines, "ts": now, "status": status, "reasons": reasons, "driver": driver,
               "driver_version": driver_version, "kernel": os.uname().release, "render": render, "wedged": wedged, "vaapi": vaapi,
               "hangs_1h": len(st["hangs"]), "last_hang": st["hangs"][-1] if st["hangs"] else None,
               "gpu_busy": busy, **res})


def programs_switch(word):
    """sudo linuxgpu-gpu-health programs on|off : the customer decides."""
    if word == "on":
        os.makedirs(os.path.dirname(PROGRAMS_ON), exist_ok=True)
        with open(PROGRAMS_ON, "w") as f:
            f.write(f"GPU use per program is written to {PROGRAMS} (last 72 hours). Delete this file to stop it.\n")
        print(f"On. GPU use per program: {PROGRAMS} (last 72 hours, stays on this server).")
    elif word == "off":
        for f in (PROGRAMS_ON, PROGRAMS):
            if os.path.exists(f):
                os.remove(f)
        print("Off. The file was deleted.")
    else:
        print("Usage: sudo linuxgpu-gpu-health programs on|off")
        return 2
    return 0


if __name__ == "__main__":
    if sys.argv[1:2] == ["programs"]:
        sys.exit(programs_switch((sys.argv[2:3] or [""])[0]))
    main()
