#!/bin/sh
# Installs linuxgpu-gpu-limit: when another server needs the GPU, only your GPU programs are slowed down, not your whole server.
#   curl -fsSL https://linuxgpu-vps.github.io/gpu-health/limit/install.sh | sudo sh
# Settings: /etc/linuxgpu/gpu-limit.conf    Remove it: sudo apt remove linuxgpu-gpu-limit
[ "$(id -u)" = 0 ] || { echo "Run it with sudo."; exit 1; }
command -v apt-get >/dev/null || { echo "This program is only available for Debian and Ubuntu for now."; exit 1; }
echo "The names of the slowed down programs and the last lines of the log are sent to your Linux GPU console."
echo "To keep them on this server: send_log = no in /etc/linuxgpu/gpu-limit.conf"
setup() {
# Linux GPU: signed repository (GitHub Pages) of the package linuxgpu-gpu-health, then the package itself. Debian, Ubuntu, Arch.
# Only this repository is refreshed. If it does not answer, the copy already on the server keeps running.
umask 022; K=$(mktemp); trap 'rm -f "$K" "$K.conf"' EXIT
cat > "$K" <<'KEY'
-----BEGIN PGP PUBLIC KEY BLOCK-----

mQINBGsw7RsBEACgRnxKypUbZ/ZkFWP9m08yOhwuQXUjwC1nQSi4I2HVlllDkRAV
yzi0yLPCsW74YQnVLczl9fG0kmqiVf4oQBIPD8bvG0RcgB5+jaFnxO7NSn76Gr4r
7lIx/KpYPuM9t/CP+g5Zq/FN0PO4i9XM28TikmjTj0DHtgrF+3LgLqNcRdkQWb7l
SCFc6DiQze0QNf+b8Lh6axAnkWWBHCzZj2wE2au9tokxT0444YQmIkOGWO2MqrUb
w8vP8JCuIxHv2fzL16iiKL/Yjt15wKnWOW3158szSx91khTWQ4iRnhJANjWaLbzk
JiPtTwHu63XvfCjc8WHL9CBddN5tDFnvYte/hnUptSIQTRfdhCt/PGnutQd2nMae
oSVNSbf09NDvdrTTNs1B1G8Q5cP7OKCSWFtgST3Q/EKdKn0Romg0ongCD8ZMK4jA
mU8aXfiKsDJYd84+bW0UugzJ05QnoMsvFoLvRXDUckvufctFSf9AGUvyZ6g0vjH5
SUIwq2cZUsRXTUlkZLrwd0bXDHi2qtNZFnsmBOxGrmwCtVCIcAhaiR/LrJtNC8WH
gJxouGkllw5b2FuLG4eexQe/+W2LLyCt8wRlrHESOiDC+z2P0/+uLNW4kepHSsdf
BEdjxwbLn03ZYLl6haIg7R34Wes3rDYzVNY8c76p85S+xSpuuR28WWedlwARAQAB
tCdMaW51eCBHUFUgdXBkYXRlcyA8Y29udGFjdEBsaW51eGdwdS5ldT6JAlEEEwEI
ADsWIQQgXj/mNAWOG1Co+fTTcpFKCrETZgUCazDtGwIbAwULCQgHAgIiAgYVCgkI
CwIEFgIDAQIeBwIXgAAKCRDTcpFKCrETZrV1EACEI540HqZe9uhsC6FrzrP7GAqR
kUxaEzXUC+z5Xkrwg7hw2dgJ/0E1EnZrMNZUFmoYNGvtTDE8b5R5+LSI89jlqAYc
39ZWKzamFz+N69k/6R1GPHZ5nioD3U97DM6QK9PYYxpEWH4TsTi/Mc5H+t8nHaOg
/wUnYrZnF4ilAK7+m0kToZ+0/+F+QxypH9tU8sVZNe8dvsDB2jnxN2sKhCwRVHUQ
x5ZD+cgdbAI3hASOwnHL5wkAKFjJwHyWElDLidZu1Lr0lLSZbTVW2jssle1YeAso
ONoopGw+7XuYRwGQrsu3I2W9mRP1U2eKZBIO3x3HjM3azYxF6epyMrjuI3xhtF34
X+a9aaoGF5NbOTOKzcXYwWqZ4hwG1v+vQZD52Uk28Q+NqnWQxZQNbfznx4co2Da9
StRN++KddGQo9XIwCMUzjyS6c0zFQzxq0Heb3SsmhQ9K7yn5VtxLmPt49Kb9FyRA
G3QevgtNs7usVEep01//i2J51Nm+faXwRibuk7wAPgbFsobt+Caky+zTnt7OfIJ4
dWXgpcXE0A92r+V/xXie5gaLrf9foRa9conamBf7Kc5JFQDwKEHpGuMOPsNo5mj5
gIcrxfjyAaGPDOJJkXmPTyIpgX/x4d8gZKKoZFUsYgYy3tKCmHjL6pZkX5wRCg3X
NbO6gHrc6uGmGmdsYA==
=x88C
-----END PGP PUBLIC KEY BLOCK-----
KEY
if command -v apt-get >/dev/null; then
  S=/etc/apt/sources.list.d/linuxgpu.sources; export DEBIAN_FRONTEND=noninteractive
  install -Dm644 "$K" /etc/apt/keyrings/linuxgpu.asc
  cat > $S <<'SOURCES'
Types: deb
URIs: https://linuxgpu-vps.github.io/gpu-health
Suites: stable
Components: main
Signed-By: /etc/apt/keyrings/linuxgpu.asc
SOURCES
  cat > /etc/apt/preferences.d/linuxgpu <<'PREF'
# Linux GPU: only the package linuxgpu-gpu-health may come from linuxgpu-vps.github.io.
Package: *
Pin: origin linuxgpu-vps.github.io
Pin-Priority: -1

Package: linuxgpu-gpu-health
Pin: origin linuxgpu-vps.github.io
Pin-Priority: 500
PREF
  try() { apt-get -q update -o Dir::Etc::sourcelist=$S -o Dir::Etc::sourceparts=- -o APT::Get::List-Cleanup=0 && apt-get -q -y install linuxgpu-gpu-health; }
elif command -v pacman >/dev/null; then
  pacman-key --add "$K" && pacman-key --lsign-key 205E3FE634058E1B50A8F9F4D372914A0AB11366 || exit 1
  R='[linuxgpu]\nSigLevel = Required DatabaseRequired\nServer = https://linuxgpu-vps.github.io/gpu-health/arch/$arch\n'
  grep -q '^\[linuxgpu\]' /etc/pacman.conf || { printf "\n# Linux GPU: GPU check program (linuxgpu-gpu-health), updated with pacman -Syu\n"; printf "$R"; } >> /etc/pacman.conf
  { printf '[options]\nArchitecture = auto\nDisableSandbox\n'; printf "$R"; } > "$K.conf"      # our repository only: never a partial upgrade
  try() { pacman --config "$K.conf" -Sy --noconfirm --needed linuxgpu-gpu-health; }
else exit 1; fi
for i in 1 2 3; do try && exit 0; sleep $((15 + i)); done
exit 1
}
extra() {
  cat > /etc/apt/preferences.d/linuxgpu-gpu-limit <<'PREF'
Package: linuxgpu-gpu-limit
Pin: origin linuxgpu-vps.github.io
Pin-Priority: 500
PREF
  export DEBIAN_FRONTEND=noninteractive
  apt-get -q -y install linuxgpu-gpu-limit && systemctl is-active -q linuxgpu-gpu-limit
}
if (setup) </dev/null && (extra) </dev/null; then echo "Installed. Settings: /etc/linuxgpu/gpu-limit.conf    Log: /var/log/linuxgpu-gpu-limit.log"
else echo "The installation failed. Our support can help: https://console.linuxgpu.eu"; exit 1; fi
