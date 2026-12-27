#!/bin/bash
# Builds linuxgpu-gpu-health_<version>_all.deb from ../gpu-health.py (22/12/2026). Run on a Debian host (dpkg-deb):
#   bash build-deb.sh <version> <outdir>
# The package takes over from the copy written by cloud-init (/usr/local/sbin + /etc/systemd/system units).
set -euo pipefail
V=${1:?version}; OUT=${2:-.}; HERE=$(cd "$(dirname "$0")" && pwd)
R=$(mktemp -d); chmod 755 "$R"; trap 'rm -rf "$R"' EXIT
install -Dm755 "$HERE/../gpu-health.py" "$R/usr/sbin/linuxgpu-gpu-health"
install -Dm644 "$HERE/linuxgpu-gpu-health.service" "$R/usr/lib/systemd/system/linuxgpu-gpu-health.service"
install -Dm644 "$HERE/linuxgpu-gpu-health.timer" "$R/usr/lib/systemd/system/linuxgpu-gpu-health.timer"
install -Dm755 "$HERE/linuxgpu-gpu-health-update" "$R/usr/sbin/linuxgpu-gpu-health-update"
install -Dm644 "$HERE/linuxgpu-gpu-health-update.service" "$R/usr/lib/systemd/system/linuxgpu-gpu-health-update.service"
install -Dm644 "$HERE/linuxgpu-gpu-health-update.timer" "$R/usr/lib/systemd/system/linuxgpu-gpu-health-update.timer"
for f in asc sources pref; do install -Dm644 "$HERE/linuxgpu.$f" "$R/usr/share/linuxgpu-gpu-health/linuxgpu.$f"; done
mkdir -p "$R/DEBIAN"
sed "s/@VERSION@/$V/" "$HERE/control" > "$R/DEBIAN/control"
for f in postinst prerm postrm; do install -m755 "$HERE/$f" "$R/DEBIAN/$f"; done
dpkg-deb --root-owner-group -Zxz --build "$R" "$OUT/linuxgpu-gpu-health_${V}_all.deb" >/dev/null
echo "$OUT/linuxgpu-gpu-health_${V}_all.deb"
