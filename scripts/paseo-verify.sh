#!/usr/bin/env bash
# paseo-verify.sh — Health check lengkap satu developer Paseo + guard produksi rootful
# Usage: sudo ./paseo-verify.sh <username> <uid> <loopback-port> [expected_rootful_count]
# Contoh: sudo ./paseo-verify.sh paseo-dev 1002 6767 10
set -euo pipefail

DEV_USER="${1:?Usage: $0 <username> <uid> <port> [rootful_count]}"
DEV_UID="${2:?Usage: $0 <username> <uid> <port> [rootful_count]}"
DEV_PORT="${3:?Usage: $0 <username> <uid> <port> [rootful_count]}"
ROOTFUL_EXPECT="${4:-}"

PASS=0; FAIL=0
ok()   { echo "🟢 $1"; PASS=$((PASS+1)); }
bad()  { echo "🔴 $1"; FAIL=$((FAIL+1)); }

DOPTS="XDG_RUNTIME_DIR=/run/user/${DEV_UID} DOCKER_HOST=unix:///run/user/${DEV_UID}/docker.sock"

# 1. Rootless dockerd hidup
if runuser -u "$DEV_USER" -- env $DOPTS docker version --format '{{.Server.Version}}' &>/dev/null; then
  ok "rootless dockerd: $(runuser -u "$DEV_USER" -- env $DOPTS docker version --format '{{.Server.Version}}')"
else bad "rootless dockerd TIDAK merespons"; fi

# 2. Container paseo jalan
STATE="$(runuser -u "$DEV_USER" -- env $DOPTS docker inspect -f '{{.State.Status}}' "paseo-${DEV_USER}" 2>/dev/null || echo missing)"
[ "$STATE" = "running" ] && ok "container paseo-${DEV_USER}: running" || bad "container paseo-${DEV_USER}: $STATE"

# 3. Daemon loopback reachable
HTTP="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${DEV_PORT}/" || echo 000)"
[ "$HTTP" != "000" ] && [ "$HTTP" != "502" ] && ok "loopback 127.0.0.1:${DEV_PORT} -> HTTP $HTTP" || bad "loopback 127.0.0.1:${DEV_PORT} -> HTTP $HTTP"

# 4. DooD: docker run dari dalam container
if runuser -u "$DEV_USER" -- env $DOPTS docker exec -u paseo "paseo-${DEV_USER}" docker run --rm hello-world 2>/dev/null | grep -q "Hello from Docker"; then
  ok "DooD: docker run hello-world dari dalam container"
else bad "DooD: docker run dari dalam container GAGAL"; fi

# 5. Codex tersedia (best-effort)
if runuser -u "$DEV_USER" -- env $DOPTS docker exec -u paseo "paseo-${DEV_USER}" sh -c "command -v codex" &>/dev/null; then
  ok "codex CLI: tersedia"
else echo "⚪ codex CLI: tidak ditemukan (opsional)"; fi

# 6. Produksi rootful count (guard)
if [ -n "$ROOTFUL_EXPECT" ]; then
  N="$(sudo docker ps -q | wc -l)"
  [ "$N" -eq "$ROOTFUL_EXPECT" ] && ok "rootful containers: $N (sesuai)" || bad "rootful containers: $N != $ROOTFUL_EXPECT (!)"
fi

echo "-----------------------------------"
echo "PASS=$PASS FAIL=$FAIL"
exit $([ "$FAIL" -eq 0 ] && echo 0 || echo 1)
