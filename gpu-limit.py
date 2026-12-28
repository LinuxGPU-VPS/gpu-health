#!/usr/bin/env python3
"""Linux GPU: slows down only the program that uses too much GPU, instead of the whole server.
Package linuxgpu-gpu-limit (2026-12-28): only on servers whose owner installs it.

When the GPU is shared and full, and this server uses more than the share of its plan while another one waits, the host writes a request
(REQUEST, through the QEMU agent): {"seq", "level", "target"}. Nobody else can ask. This program then pauses the biggest GPU programs for a
part of every 100 ms (level 50 = they run half of the time) so that the rest of the server stays fast. No request = no limit at all.
A program is put in a child of its own cgroup, so it keeps its service, container and limits; nothing is killed.
The host also says when this server is above its plan and nobody else needs the GPU ("info": "allowed"): nothing is slowed down, the log says so.
STATUS is what the host reads back: level, names of the programs slowed down, last lines of the log. Names only: no arguments, no files.
Settings of the owner in CONF, read again within a second: "enabled = no" = never slows anything down; "send_log = no" = the names and the
log stay on the server, the host only sees the level and how many programs are slowed down. By default (DEFAULTS) they are sent: the installer,
the settings file and the README say so, and nobody gets this package without installing it.
No request for EXPIRE_S (host stopped, server moved): everything runs normally again. `--release` (ExecStopPost) undoes all after a crash.
"""
import glob, json, os, re, signal, sys, threading, time

VERSION = "1.0.1"      # changed by the publishing script
REQUEST, STATUS, LOG = "/run/linuxgpu-gpu-limit.request", "/run/linuxgpu-gpu-limit.json", "/var/log/linuxgpu-gpu-limit.log"
CONF, DEFAULTS = "/etc/linuxgpu/gpu-limit.conf", {"enabled": True, "send_log": True}
CG, CHILD = "/sys/fs/cgroup", "linuxgpu-limit"
EXPIRE_S, EVERY_S, PERIOD_S, LOG_MAX, MIN_PCT = 60, 1.0, 0.1, 1_000_000, 3
# the screen of the customer: pausing these would freeze everything they see
DISPLAY = re.compile(r"^(kwin_|Xorg|Xwayland|Xvnc|Xtigervnc|weston|gnome-shell|plasmashell|krdpserver|xfwm4|sunshine|systemd|sshd|qemu-ga)", re.I)


def settings(path=None):
    """{"enabled": bool, "send_log": bool}; DEFAULTS without a file or a line."""
    out = dict(DEFAULTS)
    try:
        for k, v in re.findall(r"(?mi)^\s*(enabled|send_log)\s*=\s*([a-z0-9]+)", open(path or CONF).read()):
            out[k.lower()] = v.lower() in ("yes", "on", "true", "1")
    except (OSError, ValueError):
        pass
    return out


def clean(name):
    return re.sub(r"[^\w .()+-]", "_", name)[:40] or "_"


def gpu_ns(proc="/proc"):
    """{pid: ns of GPU time of its busiest engine class}. A client shared by two processes belongs to the highest pid (the application)."""
    seen, out = set(), {}
    for fd in sorted(glob.glob(proc + "/[0-9]*/fdinfo/*"), key=lambda f: -int(f.split("/")[-3])):
        try:
            txt = open(fd).read()
        except OSError:
            continue
        cid = re.search(r"drm-client-id:\s*(\d+)", txt)
        if not cid or cid.group(1) in seen:
            continue
        seen.add(cid.group(1))
        e = out.setdefault(int(fd.split("/")[-3]), {})
        for eng, ns in re.findall(r"drm-engine-([a-z-]+):\s*(\d+) ns", txt):
            e[eng] = e.get(eng, 0) + int(ns)
    return {pid: max(e.values(), default=0) for pid, e in out.items()}


def choose(use, held, names, target):
    """pids to slow down as well: the biggest ones first, until what is left alone fits in the share of the plan."""
    free = {p: u for p, u in use.items() if p not in held and u >= MIN_PCT}
    left, more = sum(free.values()), []
    for p, u in sorted(free.items(), key=lambda x: -x[1]):
        if left <= target and (held or more):
            break
        if not DISPLAY.match(names.get(p, "")):
            more.append(p); left -= u
    return more


def write(path, text):
    with open(path, "w") as f:
        f.write(text)


def undo(d):
    """Thaw a cgroup of ours, give its processes back to the parent, remove it."""
    try:
        write(d + "/cgroup.freeze", "0")
        for _ in range(5):
            pids = open(d + "/cgroup.procs").read().split()
            if not pids:
                break
            for p in pids:
                try:
                    write(os.path.dirname(d) + "/cgroup.procs", p)
                except OSError:
                    pass
        os.rmdir(d)
    except OSError:
        pass


def undo_all():
    for root, dirs, _ in os.walk(CG):
        if CHILD in dirs:
            undo(os.path.join(root, CHILD))


class Limiter:
    def __init__(self):
        self.level, self.dirs, self.lock, self.wake = 100, set(), threading.Lock(), threading.Event()
        self.names, self.events, self.n, self.state = {}, [], int(time.time()), "normal"
        self.set = dict(DEFAULTS)
        threading.Thread(target=self.pulse, daemon=True).start()

    def log(self, text):
        self.n += 1
        if self.set["send_log"]:      # what is written while it is off is never sent later either
            self.events = (self.events + [{"n": self.n, "t": int(time.time()), "text": text}])[-20:]
        try:
            if os.path.exists(LOG) and os.path.getsize(LOG) > LOG_MAX:
                os.replace(LOG, LOG + ".1")
            with open(LOG, "a") as f:
                f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + text + "\n")
        except OSError:
            pass

    def freeze(self, on):
        with self.lock:
            for d in list(self.dirs):
                try:
                    write(d + "/cgroup.freeze", "1" if on else "0")
                except OSError:      # the program ended and its service is gone
                    self.dirs.discard(d)

    def pulse(self):
        while True:
            level = self.level
            if level >= 100 or not self.dirs:
                self.wake.wait(0.2); self.wake.clear(); continue
            run = PERIOD_S * level / 100
            self.freeze(False); time.sleep(run); self.freeze(True); time.sleep(PERIOD_S - run)
            if self.level >= 100:
                self.freeze(False)

    def hold(self, pid, name):
        cg = open(f"/proc/{pid}/cgroup").read().split("0::")[-1].strip()
        if cg.endswith("/" + CHILD):
            return False
        d = CG + cg.rstrip("/") + "/" + CHILD
        with self.lock:
            os.makedirs(d, exist_ok=True)
            write(d + "/cgroup.procs", str(pid))
            self.dirs.add(d)
        self.names[pid] = name
        return True

    def release(self):
        self.level = 100
        with self.lock:
            for d in self.dirs:
                undo(d)
            self.dirs.clear()
        self.names.clear()

    def status(self, seq):
        write(STATUS + ".tmp", json.dumps({"v": 2, "version": VERSION, "ts": int(time.time()), "seq": seq, "level": self.level, "state": self.state, "off": not self.set["enabled"],
                                           "held": len(self.names), "programs": sorted(set(self.names.values()))[:10] if self.set["send_log"] else [],
                                           "events": self.events}))
        os.chmod(STATUS + ".tmp", 0o644); os.replace(STATUS + ".tmp", STATUS)


def request():
    try:
        r = json.loads(open(REQUEST).read(4096))
        return {"info": r.get("info"), "use": min(100.0, max(0.0, float(r.get("use") or 0))), "seq": int(r["seq"]), "level": min(100, max(1, int(r["level"]))), "target": min(100.0, max(1.0, float(r["target"])))}
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return None


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    undo_all()
    if os.path.exists(REQUEST):
        os.unlink(REQUEST)      # an old request must not count
    lim, seq, fresh, prev, prev_t, last = Limiter(), 0, 0.0, {}, 0.0, None
    lim.status(seq)
    while True:
        time.sleep(EVERY_S)
        r = last = request() or last      # read while the host writes it: the one before still counts, until EXPIRE_S
        now, conf = time.monotonic(), settings()
        if conf != lim.set:
            if not conf["send_log"]:
                lim.events = []
            lim.set = conf
            lim.log("Settings: limit " + ("on" if conf["enabled"] else "off") + ", log " + ("sent to the console" if conf["send_log"] else "kept on this server"))
        if not conf["enabled"]:
            if lim.level < 100 or lim.names:
                lim.release()
            lim.state, prev, last = "off", {}, None
            if r:
                seq, fresh = r["seq"], 0.0      # an old request must not count when it is switched on again
            lim.status(0)
            continue
        if lim.state == "off":
            lim.state = "normal"
        if r and r["seq"] != seq:
            seq, fresh = r["seq"], now
            if r["info"] == "allowed":
                lim.state = "above plan, allowed"
                lim.log(f"GPU above the plan ({r['use']:.0f} % used, plan {r['target']:.0f} %): allowed for now, no other server needs it")
            elif r["info"] == "within":
                lim.state = "normal"; lim.log("GPU use within the plan again")
            elif r["info"] == "needed":
                lim.state = "normal"; lim.log("Another server needs the GPU now: back to the share of the plan")
        level = r["level"] if r and now - fresh < EXPIRE_S else 100
        if level >= 100:
            if lim.level < 100:
                lim.log("GPU limit ended, all programs run normally" + ("" if r and now - fresh < EXPIRE_S else " (no news from the host)"))
                lim.release(); lim.state = "normal"
            prev = {}
            lim.status(seq)
            continue
        ns = gpu_ns(); dt = (now - prev_t) * 1e9
        use = {p: 100 * max(0, v - prev[p]) / dt for p, v in ns.items() if p in prev} if prev else {}
        prev, prev_t = ns, now
        lim.names = {p: n for p, n in lim.names.items() if os.path.isdir(f"/proc/{p}")}
        names = {}
        for p in use:
            try:
                names[p] = clean(open(f"/proc/{p}/comm").read().strip())
            except OSError:
                pass
        added = []
        for p in choose({p: u for p, u in use.items() if p in names}, lim.names, names, r["target"]):
            try:
                if lim.hold(p, names[p]):
                    added.append(names[p])
            except OSError:
                pass            # it just ended
        if level != lim.level and (lim.names or added):
            what = ", ".join(sorted(set(lim.names.values())))
            lim.log(f"GPU shared and full, plan share {r['target']:.0f} %: {what} slowed down to {level} % of the time" if level < lim.level else
                    f"GPU limit eased step by step: {what} allowed {level} % of the time")
            lim.level, lim.state = level, "slowed down"; lim.wake.set()
        lim.status(seq)


if __name__ == "__main__":
    if "--release" in sys.argv:
        undo_all(); sys.exit(0)
    main()
