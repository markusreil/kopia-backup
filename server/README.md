# kopia server

Server image (`Dockerfile`, `docker/`). The compose deployment that runs it
(`docker-compose.yml`, `docker-compose.nfs.yml`, `env.example`) lives at
the repo root.

## Image

`FROM kopia/kopia:${KOPIA_VERSION}` plus `openssl` for the first-boot
self-signed cert. `BASE_IMAGE` records the upstream image; `BUILD_DATE` is
stamped at build time. Upstream entrypoint is overridden with our own.

Contents (`docker/`):

- `entrypoint.sh` — creates the repo, connects locally, provisions the
  conduit user (add-or-keep), generates/persists the TLS cert, writes the
  fingerprint file, then `exec`s `kopia server start`.
- `healthcheck.sh` — Docker `HEALTHCHECK` (30s interval, 5s timeout, 10s
  start period, 3 retries): requests `https://127.0.0.1:51515/` and passes
  only on HTTP 200 (basic auth disabled) or 401 (basic auth enabled).

First start creates the filesystem repository in `/repo`, a self-signed
4096-bit TLS cert (valid 10 years, persisted in `/repo/certs/`), and the
client conduit user; restarts reuse all three. The cert fingerprint is
written to `/repo/certs/fingerprint` — clients pin it via
`KOPIA_SERVER_FINGERPRINT`. Everything stateful lives in `/repo`, so
that path must be a persisted volume.

## Compose deployment

Central backup server for all clusters. Attaches to the Caddy proxy's
`web-proxy` network only; agents always connect through the public proxy
interface. Start the proxy cluster first so `web-proxy` exists.

From the repo root:

```sh
cp env.example .env   # edit secrets/domain
docker compose up -d
docker compose exec server cat /repo/certs/fingerprint
```

- No published ports: the UI/API serve on `:51515` on the proxy network.
  Both UI and agent API are routed through the Caddy proxy cluster
  (`caddy-docker-proxy` labels: `caddy`, `caddy.reverse_proxy`, and
  `caddy.tls` via `KOPIA_CADDY_TLS`, defaulting to Caddy's internal CA).
  Agents must reach the proxy's public HTTPS address and the proxy must
  forward HTTP/2/gRPC to the upstream: kopia always serves TLS
  (`https://<upstream>:51515`) and Caddy needs
  `transport http { tls_insecure_skip_verify }` so HTTP/2 negotiates.
- The entrypoint creates the repository, TLS cert, and client conduit user
  (`root@<host>` from `.env`) only if missing; restarts reuse all three.
  Rotating a client password: change `.env` and recreate the user
  server-side (the entrypoint never overwrites).
- For agents behind a TLS-terminating proxy, see the root README's proxy
  section (HTTPS upstream, optional fingerprint, trusted proxy CA).

### NFS-backed repository

Load `docker-compose.nfs.yml` on top of the base file to keep the
repository on an NFS share instead of a local docker volume. Steering is
via `COMPOSE_FILE` in `.env` (one-variable switch, no `-f` flags):

```sh
COMPOSE_FILE=docker-compose.yml:docker-compose.nfs.yml
```

plus `NFS_ADDR` (NFS server), `NFS_PATH` (export path), and optional
`NFS_OPTS` (default `rw,nfsvers=4`); all documented in `env.example`.
Missing NFS vars fail `docker compose config` fast, and the base file
still validates without them.

NFS notes: export NFSv4 (kopia relies on file locking), and give the
backup host write access as root — the server runs as root, so a
root-squashing export maps its files to `nobody` (`no_root_squash` for
this host, or matching `anonuid`/`anongid`, is cleaner). Removing the
volume (`down -v`) only detaches the mount; the files persist on the
NFS export.

### Compose env vars

- `SERVER_VERSION` (default `0.1.0`) — `mreil/kopia-server` image tag.
- `KOPIA_REPOSITORY_PASSWORD` (required) — encrypts the repository.
- `KOPIA_SERVER_USER` / `KOPIA_SERVER_PASSWORD` (required unless
  `KOPIA_DISABLE_BASIC_AUTH=true`) — UI/API and control credentials.
- `KOPIA_DISABLE_BASIC_AUTH` (default `false`) — set to `true` only behind
  trusted proxy SSO: starts kopia passwordless, so anyone reaching
  `:51515` directly (web-proxy network) gets full access with no login.
  **Known bug (kopia 0.22.1):** the gRPC authenticator is left nil, so any
  agent connection panics and kills the server (`authenticateGRPCSession`).
  Do not enable while agents back up to this server; `test/proxy.robot`
  encodes the current panic until a `KOPIA_VERSION` bump fixes it. For a
  passwordless UI, keep basic auth enabled and inject the `Authorization`
  header at Caddy (see the root README's "Passwordless UI with Caddy header
  injection" section).
- `KOPIA_CADDY_TLS` (default `internal`) — Caddy TLS mode: `internal`
  (self-signed LAN cert) or empty for ACME.
- `KOPIA_CLIENT_USER` / `KOPIA_CLIENT_HOST` / `KOPIA_CLIENT_PASSWORD`
  (required) — the provisioned conduit identity, kopia `user@host` form.

## Image env vars (all required unless noted)

- `KOPIA_REPOSITORY_PASSWORD` — password for the filesystem repository.
- `KOPIA_CLIENT_USER` / `KOPIA_CLIENT_HOST` — conduit user provisioned
  as `<user>@<host>` (e.g. `root@my-cluster`).
- `KOPIA_CLIENT_PASSWORD` — password for the conduit user.
- `KOPIA_SERVER_USER` / `KOPIA_SERVER_PASSWORD` — UI and server-control
  credentials.
- `KOPIA_DISABLE_BASIC_AUTH` (optional, default `false`) — set to `true`
  to run without a password (logs a warning; anyone reaching :51515 has
  full access). **Known bug (kopia 0.22.1):** leaves the gRPC authenticator
  nil; an agent connection panics and kills the server. UI-only; not
  compatible with agents.
