#!/usr/bin/env python3
"""Builds the Arch package linuxgpu-gpu-health-<version>-1-any.pkg.tar.zst (needs zstd): build-arch.py <version> <outdir>"""
import io, pathlib, subprocess, sys, tarfile, time
ver, out = sys.argv[1], pathlib.Path(sys.argv[2])
here = pathlib.Path(__file__).resolve().parent
unit = (here / "linuxgpu-gpu-health.service").read_text().replace("/usr/sbin/", "/usr/bin/")
files = {"usr/bin/linuxgpu-gpu-health": ((here.parent / "gpu-health.py").read_bytes(), 0o755),
         "usr/lib/systemd/system/linuxgpu-gpu-health.service": (unit.encode(), 0o644),
         "usr/lib/systemd/system/linuxgpu-gpu-health.timer": ((here / "linuxgpu-gpu-health.timer").read_bytes(), 0o644)}
now = int(time.time())
info = f"""pkgname = linuxgpu-gpu-health
pkgbase = linuxgpu-gpu-health
pkgver = {ver}-1
pkgdesc = Linux GPU - GPU check: GPU health and GPU use per program
url = https://github.com/LinuxGPU-VPS/gpu-health
builddate = {now}
packager = Linux GPU <contact@linuxgpu.eu>
size = {sum(len(d) for d, _ in files.values())}
arch = any
depend = python
depend = systemd
"""
buf = io.BytesIO()
with tarfile.open(fileobj=buf, mode="w", format=tarfile.PAX_FORMAT) as t:
    def add(name, data=None, mode=0o755):
        i = tarfile.TarInfo(name); i.mtime, i.mode, i.uname, i.gname = now, mode, "root", "root"
        if data is None: i.type = tarfile.DIRTYPE
        else: i.size = len(data)
        t.addfile(i, None if data is None else io.BytesIO(data))
    add(".PKGINFO", info.encode(), 0o644); add(".INSTALL", (here / "arch.install").read_bytes(), 0o644)
    for d in sorted({str(p) for f in files for p in list(pathlib.PurePath(f).parents)[:-1]}): add(d)
    for f, (data, mode) in files.items(): add(f, data, mode)
p = out / f"linuxgpu-gpu-health-{ver}-1-any.pkg.tar.zst"
p.write_bytes(subprocess.run(["zstd", "-19", "-q", "-c"], input=buf.getvalue(), stdout=subprocess.PIPE, check=True).stdout)
print(p)
