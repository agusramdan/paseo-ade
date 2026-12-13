#!/usr/bin/env bash
# create-paseo-developer.sh — Provision 1 developer Paseo di VPS (rootless, per-user isolation)
# Usage: sudo ./create-paseo-developer.sh <username> <uid> <loopback-port>
# Contoh: sudo ./create-paseo-developer.sh budi 1003 6768
#
# Prasyarat (sekali per VPS):
#   - rootless docker base packages: uidmap, dbus-user-session, slirp4netns, fuse-overlayfs
#   - AppArmor profile per-binary: /etc/apparmor.d/usr.bin.rootlesskit dengan flags=(unconfined)
#   - /etc/subuid & /etc/subgid lines untuk tiap dev: <user>:<subuid-start>:65536
#
# Yang dibuat script ini (per developer):
#   1. Linux user dengan subuid/subgid range unik
#   2. Linger enable (systemd user manager jalan walau tidak login)
#   3. Rootless dockerd (systemd user unit) — install per user
#   4. Directory workspace: $HOME/paseo/home  (bind -> /home/paseo di container)
#   5. compose.yaml (container paseo, loopback port, PASEO_PASSWORD acak)
#   6. Dockerfile child image (paseo base + docker CLI + codex)
#   7. Build image + compose up
#
# Setelah script: bagikan PASEO_PASSWORD ke developer + generate pairing link via `paseo pair`.
set -euo pipefail

DEV_USER="${1:?Usage: $0 <username> <uid> <loopback-port>}"
DEV_UID="${2:?Usage: $0 <username> <uid> <loopback-port>}"
DEV_PORT="${3:?Usage: $0 <username> <uid> <loopback-port>}"
PASEO_VERSION="${PASEO_VERSION:-0.21.2}"
CODEX_INSTALL="${CODEX_INSTALL:-1}"

# Base subuid: configurable via env SUBUID_BASE (default 231072 seperti setup VPS pertama).
# Pastikan range per user TIDAK tumpang tindih dengan user lain di /etc/subuid.
SUBUID_BASE="${SUBUID_BASE:-231072}"
SUBUID_START="$((SUBUID_BASE + (DEV_UID - 1002) * 70000))"   # offset unik per user
HOME_DIR="/home/${DEV_USER}"
WORK_DIR="${HOME_DIR}/paseo"
PASSWORD="$(openssl rand -hex 16)"

[ "$(id -u)" -eq 0 ] || { echo "Run as root"; exit 1; }
id "$DEV_USER" &>/dev/null && { echo "User $DEV_USER sudah ada"; exit 1; }

echo "==> [1/7] Buat user $DEV_USER (uid=$DEV_UID) + subuid range"
useradd -m -u "$DEV_UID" -s /bin/bash "$DEV_USER"
usermod --add-subuids "${SUBUID_START}-$((SUBUID_START+65535))" --add-subgids "${SUBUID_START}-$((SUBUID_START+65535))" "$DEV_USER"

echo "==> [2/7] Enable linger (systemd user manager persisten)"
loginctl enable-linger "$DEV_USER"

echo "==> [3/7] Install rootless docker utk $DEV_USER"
runuser -u "$DEV_USER" -- env XDG_RUNTIME_DIR="/run/user/${DEV_UID}" \
  dockerd-rootless-setuptool.sh install

echo "==> [4/7] Siapkan workdir + bind home"
mkdir -p "${WORK_DIR}/home/projects"
chown -R "$DEV_USER:$DEV_USER" "$WORK_DIR"

echo "==> [5/7] Tulis Dockerfile (child image: paseo + docker CLI + codex)"
cat > "${WORK_DIR}/Dockerfile" <<EOF
FROM ghcr.io/getpaseo/paseo:${PASEO_VERSION}

USER root
RUN apt-get update \\
 && apt-get install -y --no-install-recommends ca-certificates curl gnupg git \\
 && install -m 0755 -d /etc/apt/keyrings \\
 && curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc \\
 && echo "deb [arch=\$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian \$(. /etc/os-release && echo \$VERSION_CODENAME) stable" > /etc/apt/sources.list.d/docker.list \\
 && apt-get update \\
 && apt-get install -y --no-install-recommends docker-ce-cli docker-compose-plugin \\
 && rm -rf /var/lib/apt/lists/*
EOF
if [ "$CODEX_INSTALL" = "1" ]; then
  echo 'RUN npm install -g @openai/codex' >> "${WORK_DIR}/Dockerfile"
fi
echo 'USER paseo' >> "${WORK_DIR}/Dockerfile"

echo "==> [6/7] Tulis compose.yaml"
cat > "${WORK_DIR}/compose.yaml" <<EOF
services:
  paseo:
    build: .
    image: paseo-agents:${PASEO_VERSION}
    container_name: paseo-${DEV_USER}
    hostname: ${DEV_USER}-dev
    restart: unless-stopped
    ports:
      - "127.0.0.1:${DEV_PORT}:6767"
    environment:
      PASEO_PASSWORD: "${PASSWORD}"
      PASEO_RELAY_ENABLED: "true"
    cpus: 1.0
    mem_limit: 2g
    volumes:
      - ${WORK_DIR}/home:/home/paseo
      - /run/user/${DEV_UID}/docker.sock:/var/run/docker.sock
EOF
chmod 600 "${WORK_DIR}/compose.yaml"

echo "==> [7/7] group_add docker.sock + build + up"
# docker.sock di path rootless dimiliki subuid-offset gid; container butuh group_add
SOCK_GID="$(stat -c %g "/run/user/${DEV_UID}/docker.sock")"
CONTAINER_GID=$((SOCK_GID - SUBUID_BASE))
if [ "$CONTAINER_GID" -lt 1 ]; then CONTAINER_GID="$SOCK_GID"; fi
sed -i "/restart: unless-stopped/i\\    group_add:\\n      - \"${CONTAINER_GID}\"" "${WORK_DIR}/compose.yaml"

runuser -u "$DEV_USER" -- env XDG_RUNTIME_DIR="/run/user/${DEV_UID}" \
  DOCKER_HOST="unix:///run/user/${DEV_UID}/docker.sock" \
  docker compose -f "${WORK_DIR}/compose.yaml" up -d --build

cat <<EOF

================ SELESAI ================
User      : ${DEV_USER}
Password  : ${PASSWORD}
Loopback  : 127.0.0.1:${DEV_PORT}
group_add : ${CONTAINER_GID} (host sock gid ${SOCK_GID} - subuid offset ${SUBUID_BASE})
Pairing   : runuser -u ${DEV_USER} -- env XDG_RUNTIME_DIR=/run/user/${DEV_UID} \\
              docker exec -u paseo paseo-${DEV_USER} paseo pair
Verifikasi: runuser -u ${DEV_USER} -- env XDG_RUNTIME_DIR=/run/user/${DEV_UID} \\
              docker exec -u paseo paseo-${DEV_USER} docker run --rm hello-world
=========================================
EOF
