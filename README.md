# kopia-backup images

[![server](https://img.shields.io/docker/v/mreil/kopia-server?sort=semver&logo=docker&label=server)](https://hub.docker.com/r/mreil/kopia-server) [![agent](https://img.shields.io/docker/v/mreil/kopia-agent?sort=semver&logo=docker&label=agent)](https://hub.docker.com/r/mreil/kopia-agent)

Two Docker images that work as a pair for kopia-based volume backups:
a central server holding the repository, and a per-cluster agent that
snapshots labeled volumes to it on a schedule.

- `server/` — extended `kopia/kopia` image (entrypoint only). Creates the
  repository, provisions the client user, and serves it over TLS (keep TLS
  enabled when a TLS-terminating proxy fronts agents). Built as
  `mreil/kopia-server:<VERSION>`.
- repo root — compose deployment for the server (`docker-compose.yml`,
  `docker-compose.nfs.yml`, `env.example`).
- `agent/` — docker-gen + kopia agent. Discovers labeled volumes in its
  Compose project (only those mounted in itself) from the local Docker
  daemon and snapshots each one to the server. Built as
  `mreil/kopia-agent:<VERSION>`.

## Usage

### Server

```sh
docker run -d --name kopia-server \
  -p 51515:51515 \
  -v kopia-repo:/repo \
  -e KOPIA_REPOSITORY_PASSWORD=secret-repo-password \
  -e KOPIA_CLIENT_USER=root \
  -e KOPIA_CLIENT_HOST=my-cluster \
  -e KOPIA_CLIENT_PASSWORD=secret-client-password \
  -e KOPIA_SERVER_USER=admin \
  -e KOPIA_SERVER_PASSWORD=secret-admin-password \
  mreil/kopia-server:<VERSION>
# Print the cert fingerprint clients must pin:
docker exec kopia-server cat /repo/certs/fingerprint
```

Server env vars (all required unless noted):

- `KOPIA_REPOSITORY_PASSWORD` — password for the filesystem repository in `/repo`.
- `KOPIA_CLIENT_USER` / `KOPIA_CLIENT_HOST` — conduit user provisioned as `<user>@<host>` (e.g. `root@dockerhost`); `KOPIA_CLIENT_HOST` is the Docker host identity shared by all project agents on that host.
- `KOPIA_CLIENT_PASSWORD` — password for the conduit user.
- `KOPIA_SERVER_USER` / `KOPIA_SERVER_PASSWORD` — UI and server-control credentials.
- `KOPIA_DISABLE_BASIC_AUTH` (optional, default `false`) — set to `true` to run without a password (logs a warning; anyone reaching :51515 has full access). **Known bug (kopia 0.22.1):** this leaves kopia's gRPC authenticator nil, so the first agent connection panics and kills the server (`authenticateGRPCSession`). Only safe for UI-only use; do not enable while agents back up to this server. The test `Agent Connection With Basic Auth Disabled Panics Server` in `test/proxy.robot` encodes the current behavior; revisit after a `KOPIA_VERSION` bump.

Behind a TLS-terminating proxy, kopia always serves TLS and the proxy must
speak HTTPS/HTTP2 to the upstream (required for agent gRPC). With
`caddy-docker-proxy`, configure the server service with these labels (no
Caddyfile edit needed; see the caddy-proxy README for general double-TLS
setup):

```yaml
labels:
  caddy: kopia.${BASE_DOMAIN}
  caddy.tls: ${KOPIA_CADDY_TLS:-internal}
  caddy.reverse_proxy: "https://{{upstreams 51515}}"
  caddy.reverse_proxy.transport: http
  caddy.reverse_proxy.transport.tls_insecure_skip_verify: ""
```

Agents then connect to the proxy with:

```sh
-e KOPIA_SERVER_URL=https://kopia.<domain>:443
# no KOPIA_SERVER_FINGERPRINT
```

The proxy's CA must be trusted inside the agent container (mounted into
`/etc/ssl/certs` or referenced via `SSL_CERT_FILE`). Basic auth stays on
unless `KOPIA_DISABLE_BASIC_AUTH=true` is also set (see the known bug above —
not compatible with agents).

#### Passwordless UI with Caddy header injection

Instead of `KOPIA_DISABLE_BASIC_AUTH` (which panics on agent gRPC), keep
basic auth enabled on kopia and have Caddy inject the credentials upstream.
This removes the browser login prompt while keeping the gRPC authenticator
intact:

```yaml
labels:
  caddy: kopia.${BASE_DOMAIN}
  caddy.tls: ${KOPIA_CADDY_TLS:-internal}
  caddy.reverse_proxy: "https://{{upstreams 51515}}"
  caddy.reverse_proxy.transport: http
  caddy.reverse_proxy.transport.tls_insecure_skip_verify: ""
  caddy.reverse_proxy.header_up: 'Authorization "Basic ${KOPIA_UI_BASIC_AUTH}"'
```

Generate the base64 value from the existing server credentials and put it
in `.env` (not git):

```sh
printf '%s' "$KOPIA_SERVER_USER:$KOPIA_SERVER_PASSWORD" | base64 -w0
# KOPIA_UI_BASIC_AUTH=<base64-output>
```

Caddy expands this to:

```caddyfile
reverse_proxy https://<upstream>:51515 {
    header_up Authorization "Basic <base64>"
    transport http {
        tls_insecure_skip_verify
    }
}
```

Caveats: this authenticates anyone who reaches the Caddy site as the
server admin (same exposure as `KOPIA_DISABLE_BASIC_AUTH`, so only behind a
trusted LAN/SSO); `header_up` applies to all requests on the site (agents
should be unaffected because kopia gRPC uses `kopia-username`/`kopia-password`
metadata, but verify an agent backup after enabling); the base64 value is
visible in `docker inspect` labels and Caddy's generated config.

### Agent

```sh
docker run -d --name kopia-agent \
  --hostname my-docker-host \
  -v /var/run/docker.sock:/tmp/docker.sock:rw \
  -v agent-state:/state \
  -v my-data:/agent/my-data:ro \
  -e DOCKER_HOST=unix:///tmp/docker.sock \
  -e KOPIA_SERVER_URL=https://kopia-server:51515 \
  -e KOPIA_SERVER_FINGERPRINT=<fingerprint-from-server> \
  -e KOPIA_CLIENT_PASSWORD=secret-client-password \
  mreil/kopia-agent:<VERSION>
```

Label a container to opt a volume in (see `test/cluster/docker-compose.yml`):

```yaml
labels:
  backup.data.enabled: "true"
  backup.data.schedule: "@daily"       # optional, default $AGENT_SCHEDULE else @daily
  backup.data.keep-daily: "7"         # optional, keep-latest/hourly/daily/weekly/monthly/annual or inherit
  backup.data.path: "/volumes/data"   # optional, kopia source path (default /mnt/<runtime volume>)
```

`<id>` may be the short Compose volume key: the agent also matches a
mount whose Docker volume name ends with `_<id>` (e.g. `backup.data.enabled`
matches `mystack_data`), so the project prefix is not needed in labels.

Mount each labeled volume read-only anywhere in the agent container (e.g.
`-v my-data:/agent/data:ro`); the agent resolves its own mount path from
Docker metadata, so the local destination does not matter. Snapshots and
retention policies use a stable source path: `/mnt/<runtime-volume-name>`
by default, or the optional `backup.<id>.path` label.

When the agent runs inside Compose, it ignores labeled containers from
other Compose projects (matched via `com.docker.compose.project`) and
renders only volumes it actually mounts. Multiple agents can therefore
run on the same Docker host, one per project, all using the host-level
`KOPIA_CLIENT_HOST` identity without snapshotting each other's volumes.

Agent env vars (all required unless noted):

- `KOPIA_SERVER_URL` — e.g. `https://server:51515` on the backup network.
- `KOPIA_SERVER_FINGERPRINT` (optional) — from the server's `/repo/certs/fingerprint`. Omit it to verify the server certificate against the system CA store instead (e.g. a proxy-terminated TLS cert).
- `KOPIA_CLIENT_PASSWORD` — this Docker host's conduit user password.
- `AGENT_SCHEDULE` (optional, default `@daily`) — default schedule for volumes with no `backup.<id>.schedule` label.
- `DOCKER_HOST` — local socket path, e.g. `unix:///tmp/docker.sock` (must match where the socket is mounted).

Both images define a Docker `HEALTHCHECK` (30s interval, 5s timeout, 3
retries). The server checks that `https://127.0.0.1:51515/` answers HTTP
200 (basic auth disabled) or 401 (basic auth enabled). The agent turns
healthy after the entrypoint hands off to supercronic, while both
supercronic and docker-gen are running and `/state/crontab` is rendered.

Healthchecks are informational in Compose: `unhealthy` does not stop,
restart, or fail the container or stack; `docker compose` reacts to health
only through `depends_on: condition: service_healthy`, and `restart`
policies react only to process exit. Disable the agent check with
`healthcheck: { disable: true }` or add an external watchdog (e.g.
`autoheal`) if you want restart-on-unhealthy. See `agent/README.md` for
details.

## Versions

- `VERSION` — this repo's own release version (SemVer, independent of the
  kopia release). `build.sh` tags both images with it; bump it and add a
  `CHANGELOG.md` entry on release.
- `versions.env` — pinned upstream build args (`KOPIA_VERSION`, docker-gen,
  yq, supercronic). Bump there and rebuild.

## Build and push

```sh
./build.sh            # local builds
./build.sh --push     # build + push both images to Docker Hub
./build.sh --push --tag latest  # override tag (default: VERSION)
```

Requires `docker login` before `--push`.

## Release

Releases are cut from this repo with its own SemVer (`VERSION`), independent
of the kopia release:

```sh
# 1. Bump the version and describe it.
#    VERSION: e.g. 0.1.0 -> 0.2.0
#    CHANGELOG.md: move entries from [Unreleased] under a new
#    `## [0.2.0] - YYYY-MM-DD` header.
# 2. Prove it.
./test.sh
# 3. Publish both images under the new tag.
./build.sh --push
# 4. Optionally float the `latest` tag.
./build.sh --push --tag latest
```

`KOPIA_VERSION` in `versions.env` (the upstream base) can change without a
repo release — it just becomes part of the next one. A repo release without
upstream changes gets a patch/minor bump per SemVer.

## Deploy

The server compose project lives at the repo root (see `server/README.md`
for the full env reference and NFS overlay). It attaches only to the
proxy's `web-proxy` network; agents reach the server through the public
proxy interface, not a shared Docker network:

```sh
cp env.example .env     # set domain, secrets, SERVER_VERSION
docker compose up -d
```

Publishing is the deploy: clusters consume images by tag, so pointing a
cluster at the new release means setting its image to
`mreil/kopia-server:<VERSION>` / `mreil/kopia-agent:<VERSION>` and
recreating (`docker compose up -d`).

## Tests

Robot Framework suites cover the image contents, proxy mode, and the full
end-to-end path:

- `test/image.robot` — structural checks (pinned binaries, helpers,
  entrypoint).
- `test/proxy.robot` — TLS server checks (basic auth on/off), the agent
  connecting without a pinned fingerprint via a trusted CA, the agent's
  gRPC session through `caddy-docker-proxy` (HTTPS/HTTP2 upstream), and the
  known kopia 0.22.1 panic when basic auth is disabled and an agent connects.
- `test/kopia.robot` — end-to-end against `test/cluster/` (demo + agent):
  snapshot visibility on the server plus a byte-identical restore. The
  suite runs the locally built images via `test/server-image.yml`, and
  generates `test/cluster/.env` itself (fingerprint injection) — never
  hand-edit it.

Build the images first, prove them with the suite, then push:

```sh
./test.sh                       # build images + run suite
./build.sh --push               # push after green suite
```

`test.sh` builds both images under test-local names
(`kopia-server-under-test:local`, `kopia-agent-under-test:local`), so the
suite never touches the official Hub tags. The e2e suite runs the compose
project from the repo root via `test/server-image.yml` and
`test/server.env`, on an isolated test `WEB_PROXY_NETWORK` so it never
collides with a deployed stack.
