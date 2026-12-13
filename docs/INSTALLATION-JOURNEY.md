# Installation Journey: Self-Hosting Paseo Agentic Development Environment on a Shared Production VPS

*Agus Ramdan — 13 December 2026*

This is the story of installing Paseo (a native-first, multi-developer AI agentic workspace) on a VPS that already runs 10 production containers — without touching any of them, and without opening a single new public port. It doubles as a checklist for generating installation prompts for other environments.

## 1. The starting point

One VPS (Tencent Singapore, 2 vCPU / 7.4 GB RAM / 79 GB disk, Ubuntu 24.04) already running:

- 10 rootful Docker containers (Odoo stacks, monitoring, Caddy reverse proxy)
- Shared Docker networks: `caddy_net`, `ai_net`, `monitoring`
- A nightly prune cron that had previously eaten a network (lesson learned: protect networks)

Goal: replace a retired orchestrator (Orca) with **Paseo** as the Agentic Development Environment, for one developer first (me), with room to grow to more developers.

### Architecture decisions (agreed up front)

| Component | Decision |
|---|---|
| Deployment | Docker Compose |
| Developer isolation | One Linux user per developer |
| Docker engine | Rootless Docker **per developer** |
| Docker integration | Docker-outside-of-Docker (DooD) |
| Paseo instance | One container per developer |
| Remote access | Native Paseo Relay (no public port!) |
| Auth | Native Paseo password + device pairing |
| Primary coding agent | Codex CLI |
| Public domain / DNS / reverse proxy | None required |

The single most important constraint: **the production environment is untouchable.** Everything we did had to pass one test — "did the 10 rootful containers survive?"

## 2. Phase by phase — what actually happened

### Phase 1–2: audit and the developer user

Read-only audit first: list all containers, networks, ports, volumes. Then create user `paseo-dev` (uid 1002) with a **unique subuid range** (`231072:65536`) and install rootless Docker for that user only.

**Gotcha #1 — Ubuntu 24.04 AppArmor blocks unprivileged user namespaces.** `dockerd-rootless.sh` died silently until we created a per-binary profile `/etc/apparmor.d/usr.bin.rootlesskit` with `flags=(unconfined)`. The profile name must be the binary path.

**Gotcha #2 — enable `loginctl enable-linger`.** Without it, the rootless dockerd (a systemd *user* service) dies when the user logs out, and nothing survives reboot.

### Phase 3–5: the Paseo container

One `compose.yaml` (chmod 600, holds `PASEO_PASSWORD`) with:

- `ports: "127.0.0.1:6767:6767"` — loopback only. Remote access goes through the native Paseo relay, so no public port, no reverse proxy, no domain.
- The base image `ghcr.io/getpaseo/paseo:0.21.2` extended with a child Dockerfile: `docker-ce-cli` + `docker-compose-plugin` (for DooD) and `npm install -g @openai/codex` (primary agent).
- Persistent home via bind: `/home/paseo-dev/paseo/home:/home/paseo`.

**Gotcha #3 — the docker.sock group.** The rootless socket at `/run/user/1002/docker.sock` is owned by host gid 232058 (a subuid-range gid). Inside the container that maps back by subtracting the subuid offset: `group_add: "987"`. Without this, `docker ps` inside the container fails with permission denied. The formula: `container_gid = host_sock_gid − subuid_start`.

**Gotcha #4 — immutability of tools.** Anything installed inside the running container dies on recreate. Fix: `docker commit` to a new tag (`paseo-agents:0.21.2-gh`) and pin the image in compose. Better: bake tools into the child Dockerfile from the start.

### Phase 6: pairing — where most of the debugging happened

Pairing is how the laptop app connects to the server. The daemon produces a pairing URL (a base64url-encoded offer blob, ~288 chars) and a QR code.

**Gotcha #5 — display truncation is the enemy.** The URL, shown in a terminal, a chat message, or a file listing, gets visually truncated with an ellipsis `...` in the *middle*. Pasting that into the app's `atob()` fails with a decoding error that looks like a Paseo bug. It isn't. Rules we now live by:

- Never copy a pairing URL from a displayed string. Always from a file on disk.
- Verify by slicing (`u[30:60]`), not by reading.
- Canonical check: 288 chars, no `...`, and the tail decodes to a JSON offer `{"v":2,...}`.
- QR codes can be verified with `pyzbar` — decode the PNG and diff against the file. (`QR_MATCH: True` = ship it.)

**Gotcha #6 — the hostname/container name is not the app label.** The container had a random hostname; renaming it (`hostname: svr-agus`) plus `--force-recreate` was safe because **the serverId is invariant across recreates** — the pairing survives. But the label shown in the app is stored *app-side, per serverId*: renaming it is an app feature ("Rename host" in the server settings), not a server-side operation. Recreating or re-pairing does not change the label.

**Gotcha #7 — password lifecycle.** The relay password lives in compose.yaml; the pairing link is effectively a password too. Never forward it through chat-visual channels; regenerate if leaked.

### Loading a project — the ownership trap

The project source (`odoo_13_addons` — 13 custom Odoo modules) existed only inside a production Docker image (`/app/odoo_13_addons`). Extracting it into the Paseo project directory worked, but files appeared as `nobody:nogroup` inside the container and were read-only.

**Gotcha #8 — bind-mount ownership under rootless Docker.** Files on a rootless bind mount must be owned by the *mapped* host uid, not the container uid. Container uid 1000 = host uid `231072 + 999 = 232071`. `chown -R 232071:232071` fixed it. `chown 1000:1000` does **not** work — the kernel maps unknown uids to `nobody`.

**Gotcha #9 — bind mounts from inside a container use HOST paths.** When an agent in the Paseo container runs `docker run -v /home/paseo/projects/...:/x`, that path is interpreted by the *rootless dockerd on the host*, which has never heard of `/home/paseo`. The correct source is the host path `/home/paseo-dev/paseo/home/projects/...`. This one produced `mkdir /home/paseo: permission denied` and cost a debugging cycle.

### Phase 7: validation (the payoff)

All green, run as the actual developer user:

1. `docker run --rm hello-world` from inside the Paseo container → "Hello from Docker!"
2. Testcontainers-style check: `postgres:10.23-alpine` up + `pg_isready` → accepting connections
3. Bind the addons project read-only into an alpine container → all 15 entries visible
4. Full realistic scenario: the production Odoo image + the project as a bind mount → runs, cleans up

And after every operation: `sudo docker ps -q | wc -l` → **10**. Untouched, every time.

### Phase 8: make it repeatable

Two scripts, one command each:

```bash
# provision a new developer end-to-end (user, subuid, linger, rootless dockerd, compose, up)
sudo /srv/paseo/scripts/create-paseo-developer.sh <user> <uid> <loopback-port>

# full health check + production guard
sudo /srv/paseo/scripts/paseo-verify.sh <user> <uid> <port> 10
```

The verify script checks rootless dockerd, container state, loopback HTTP, DooD (`hello-world`), codex presence, **and the rootful container count** — the production guard is a first-class check, not an afterthought.

## 3. The prompt-generation checklist

For generating an installation prompt for a new environment, make sure the prompt includes:

1. **The constraint inventory** — what already runs, what must never be touched, how to verify it (container count, port list, network list).
2. **Architecture decisions as a table** — tool choices, isolation model, access model; forbid adding components without approval.
3. **The four known traps** (with fixes): AppArmor userns block → per-binary unconfined profile; rootless sock gid → group_add = host_gid − subuid_offset; bind-mount ownership → chown to mapped host uid; bind-mount paths → always host paths.
4. **Verification as commands, not vibes** — loopback HTTP check, `hello-world` via DooD, testcontainers smoke test, rootful count after *every* phase.
5. **Pairing hygiene** — file-based transfer, no display copy, QR cross-check, serverId invariance, label-vs-hostname distinction.
6. **Rollback per phase** — written before execution.
7. **Acceptance criteria** — explicit list (loopback reachable, login works, agent CLI present, isolation, DooD, testcontainers, reboot survival).

## 4. Final state

| Item | Value |
|---|---|
| Paseo server | `svr-agus`, image `paseo-agents:0.21.2-gh`, relay connected |
| Access | Loopback 6767 + native relay; password + device pairing |
| Projects | `odoo_13_addons` (13 custom AMR modules for Odoo 13) |
| Agents | Codex CLI primary |
| Production impact | Zero (10 rootful containers intact throughout) |
| Repeatability | 2 scripts, fully idempotent per developer |
