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
  fingerprint file (unless `KOPIA_DISABLE_TLS=true`), then `exec`s
  `kopia server start`.

First start creates the filesystem repository in `/repo`, a self-signed
4096-bit TLS cert (valid 10 years, persisted in `/repo/certs/`), and the
client conduit user; restarts reuse all three. The cert fingerprint is
written to `/repo/certs/fingerprint` — clients pin it via
`KOPIA_SERVER_FINGERPRINT`. Everything stateful lives in `/repo`, so
that path must be a persisted volume.

## Compose deployment

Central backup server for all clusters. Owns the shared `kopia-backup`
docker network (under that exact name) which every client cluster joins as
`external: true`. Start this cluster first.

From the repo root:

```sh
cp env.example .env   # edit secrets/domain
docker compose up -d
docker compose exec server cat /repo/certs/fingerprint
```

- No published ports: the UI/API serve on `:51515` on the backup and proxy
  networks. The web UI is routed through the Caddy proxy cluster
  (`caddy-docker-proxy` labels: `caddy`, `caddy.reverse_proxy`, and
  `caddy.tls` via `KOPIA_CADDY_TLS`, defaulting to Caddy's internal CA);
  kopia clients keep connecting directly over the backup network, since the
  proxy only forwards the UI's HTTPS, not the clients' gRPC stream.
- The entrypoint creates the repository, TLS cert, and client conduit user
  (`root@<host>` from `.env`) only if missing; restarts reuse all three.
  Rotating a client password: change `.env` and recreate the user
  server-side (the entrypoint never overwrites).
- For agents behind a TLS-terminating proxy, see the root README's proxy
  section (`KOPIA_DISABLE_TLS=true` and optional fingerprint).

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
  `:51515` directly (both `kopia-backup` and `web-proxy` networks) gets
  full access with no login.
- `KOPIA_DISABLE_TLS` (default `false`) — set to `true` to serve plain HTTP
  for a TLS-terminating proxy; no cert/fingerprint is generated.
- `KOPIA_CADDY_TLS` (default `internal`) — Caddy TLS mode: `internal`
  (self-signed LAN cert) or empty for ACME.
- `KOPIA_NETWORK` (default `kopia-backup`) — shared client network name.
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
  full access).
- `KOPIA_DISABLE_TLS` (optional, default `false`) — set to `true` to run
  plain HTTP (kopia `--insecure`) for a TLS-terminating proxy; skips cert
  generation, removes the stale fingerprint file, and logs a notice.
  Kopia clients still require `https://` — terminate TLS at the proxy.
