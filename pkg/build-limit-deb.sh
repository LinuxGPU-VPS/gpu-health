#!/bin/bash
# Builds linuxgpu-gpu-limit_<version>_all.deb from ../gpu-limit.py. Run on a Debian host (dpkg-deb): bash build-limit-deb.sh <version> <outdir>
set -euo pipefail
V=${1:?version}; OUT=${2:-.}; HERE=$(cd "$(dirname "$0")" && pwd)
R=$(mktemp -d); chmod 755 "$R"; trap 'rm -rf "$R"' EXIT
install -Dm755 "$HERE/../gpu-limit.py" "$R/usr/sbin/linuxgpu-gpu-limit"
install -Dm644 "$HERE/linuxgpu-gpu-limit.service" "$R/usr/lib/systemd/system/linuxgpu-gpu-limit.service"
install -Dm644 "$HERE/gpu-limit.conf" "$R/etc/linuxgpu/gpu-limit.conf"
mkdir -p "$R/DEBIAN"; echo /etc/linuxgpu/gpu-limit.conf > "$R/DEBIAN/conffiles"      # an update never replaces the settings of the owner
sed "s/@VERSION@/$V/" "$HERE/limit.control" > "$R/DEBIAN/control"
for f in postinst prerm postrm; do install -m755 "$HERE/limit.$f" "$R/DEBIAN/$f"; done
dpkg-deb --root-owner-group -Zxz --build "$R" "$OUT/linuxgpu-gpu-limit_${V}_all.deb" >/dev/null
echo "$OUT/linuxgpu-gpu-limit_${V}_all.deb"
