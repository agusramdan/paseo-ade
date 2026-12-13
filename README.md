# Paseo ADE — Self-Hosted Agentic Development Environment

Deploy [Paseo](https://paseo.sh) (native-first, multi-developer AI agentic workspace) on an **existing production VPS** — without touching running services, without opening any public port.

Proven on: Ubuntu 24.04, shared VPS (2 vCPU / 7.4 GB), 10 rootful production containers untouched.

## What you get

Per developer:

- A dedicated Linux user with a **unique subuid range** (full isolation)
- A **rootless Docker daemon** owned by that user (they can never touch production)
- One Paseo container behind `127.0.0.1` — remote access via **native Paseo Relay** (no domain, no reverse proxy, no public port)
- DooD (docker-outside-of-docker): the agent can run testcontainers
- Codex CLI baked into the image (swap for your agent of choice)
- Reboot survival (systemd linger + restart policy)
- One-command provisioning and one-command health check

## Repository layout

```
scripts/
  create-paseo-developer.sh   # provision a developer end-to-end
  paseo-verify.sh             # 6-point health check + production guard
docs/
  INSTALLATION-JOURNEY.md     # full experience report: every trap + fix
  PROMPT-INSTALLASI-v2.md     # ready-to-use installation prompt for AI agents
```

## Quick start

### 0. Prerequisites (once per VPS)

```bash
# rootless docker base packages
sudo apt install -y uidmap dbus-user-session slirp4netns fuse-overlayfs curl

# AppArmor fix (Ubuntu 23.10+/24.04 blocks unprivileged userns)
sudo tee /etc/apparmor.d/usr.bin.rootlesskit > /dev/null <<'EOF'
abi <abi/4.0>,
include <tunables/global>
profile /usr/bin/rootlesskit flags=(unconfined) {
  include <abstractions/base>
}
EOF
sudo systemctl restart apparmor
```

Then log out/in once (subuid reload).

### 1. Provision a developer

```bash
sudo ./scripts/create-paseo-developer.sh <username> <uid> <loopback-port>
# example:
sudo ./scripts/create-paseo-developer.sh alice 1003 6768
```

What it does: creates the user + subuid range → enables linger → installs rootless dockerd (systemd user unit) → writes child Dockerfile (paseo + docker CLI + compose + codex) → writes `compose.yaml` (loopback port, random password, resource limits) → builds and starts.

The script prints the generated `PASEO_PASSWORD` and the pairing command. **Copy it from the terminal output into a file, not through chat displays** (truncation corrupts pairing URLs — see the journey doc, trap T5).

### 2. Pair your device

```bash
# as the developer user:
runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1003 \
  DOCKER_HOST=unix:///run/user/1003/docker.sock \
  docker exec -u paseo paseo-alice paseo pair
```

Open the Paseo app on your laptop, add a server, paste the pairing URL **from the file**, then log in with `PASEO_PASSWORD`.

### 3. Verify everything (including production)

```bash
sudo ./scripts/paseo-verify.sh alice 1003 6768 10
#                                              ^^ number of rootful production containers that must remain intact
```

Expected output:

```
🟢 rootless dockerd: 29.9.0
🟢 container paseo-alice: running
🟢 loopback 127.0.0.1:6768 -> HTTP 200
🟢 DooD: docker run hello-world dari dalam container
🟢 codex CLI: tersedia
🟢 rootful containers: 10 (sesuai)
```

## Daily operations

```bash
# health check
sudo ./scripts/paseo-verify.sh alice 1003 6768 10

# recreate the container (pairing SURVIVES — serverId is invariant)
runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1003 \
  DOCKER_HOST=unix:///run/user/1003/docker.sock \
  docker compose -f /home/alice/paseo/compose.yaml up -d --force-recreate

# rollback a developer entirely (production untouched)
sudo docker compose -f /home/alice/paseo/compose.yaml down
sudo loginctl disable-linger alice && sudo userdel -r alice
```

## Using this repo as an AI-agent prompt

`docs/PROMPT-INSTALLASI-v2.md` is a self-contained installation prompt encoding 9 verified traps (T1–T9): AppArmor userns block, docker.sock gid mapping, bind-mount uid mapping, host-path bind mounts, pairing-URL truncation, tool persistence, linger, app-side labels, and serverId invariance.

Give it to your DevOps agent (Hermes / Codex / Claude Code) together with your host specs, and it will install with the traps already fixed.

## Docs

- [Installation journey — the full story](docs/INSTALLATION-JOURNEY.md)
- [Installation prompt v2 (for AI agents)](docs/PROMPT-INSTALLASI-v2.md)

## Security notes

- `PASEO_PASSWORD` lives in `compose.yaml` (chmod 600) — treat as a secret.
- A pairing link is **equivalent to a password**: never forward through chat, regenerate if leaked.
- The Paseo daemon listens on loopback only; all remote traffic goes through the native relay.
- Each developer's rootless daemon is namespaced by subuid — no shared docker socket, no root Docker access.

## License

MIT
