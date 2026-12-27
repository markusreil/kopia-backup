# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0/).

## [0.5.0] - 2026-12-27

### Changed

- `agent`: scope snapshots to the agent's own Compose project and only
  volumes actually mounted in the agent, so multiple project agents on one
  Docker host can share the host-level `KOPIA_CLIENT_HOST` identity without
  snapshotting each other's volumes. Self-identification uses the container
  ID (from the Docker-managed hostname bind mount) instead of the hostname.

## [0.4.0] - 2026-12-27

### Added

- `server` and `agent`: define Docker `HEALTHCHECK`s. The server probes
  `https://127.0.0.1:51515/` (200 or 401); the agent is healthy once
  startup completes and supercronic plus docker-gen are running.

## [0.3.0] - 2026-12-27

### Added

- `agent`: labels may now include `backup.<id>.path` to override the
  stable kopia snapshot/policy source path (default
  `/mnt/<runtime-volume-name>`).

### Changed

- `agent`: the agent no longer requires volumes to be mounted at
  `/mnt/<volume>`. docker-gen resolves the agent container's own mount
  destinations from Docker metadata and passes the local path to
  `snapshot-volume`; `kopia snapshot create --override-source` keeps the
  repository source path (and policies) stable regardless of local mount
  path.

## [0.2.1] - 2026-12-27

### Added

- `test/proxy.robot`: verifies the agent's gRPC session through
  `caddy-docker-proxy` with the labels used by the compose stack.

### Removed

- `server`: removed the `KOPIA_DISABLE_TLS` option. Kopia's gRPC requires
  TLS/HTTP2 (the plain-HTTP server has no h2c), so a plain-HTTP upstream
  cannot serve agents behind a proxy; the server always generates/serves TLS.

### Fixed

- `agent`: backup labels may now use the short Compose volume key without
  the project prefix. `<id>` matches a mount whose runtime Docker volume
  name ends with `_<id>` (e.g. `backup.data.enabled` matches
  `mystack_data`), alongside exact volume name, destination path, and
  destination basename.
- Server compose Caddy labels now proxy `https://<upstream>:51515` with
  `transport http { tls_insecure_skip_verify }` so Caddy negotiates HTTP/2
  to kopia; kopia's plain-HTTP server has no h2c, so agent gRPC sessions
  hung behind the previous HTTP upstream. Removed the now-unused shared
  `kopia-backup` network (agents connect through the public proxy).

## [0.2.0] - 2026-12-24

### Changed

- Integrated the server compose deployment (`docker-compose.yml`,
  `docker-compose.nfs.yml`, `env.example`, deployment docs and agent rules)
  at the repo root; the e2e suite now runs that local stack on isolated test
  networks instead of a sibling `docker-backup` repo.
- `server`: `KOPIA_DISABLE_TLS=true` serves plain HTTP for a
  TLS-terminating reverse proxy (`--insecure`, no cert generation).
  `agent`: `KOPIA_SERVER_FINGERPRINT` is now optional; when unset kopia
  verifies the server certificate against the system CA store.
- `server`: fixed `KOPIA_DISABLE_BASIC_AUTH=true` against kopia 0.22 —
  `--without-password` now requires `--insecure` (the old
  `--allow-extremely-dangerous-unauthenticated-server-on-the-network` flag
  no longer exists). Also restored the server image `ENTRYPOINT` override.
- `snapshot-volume` logs kopia's error output when a policy or snapshot run
  fails, instead of discarding it. A failed backup still fails only that
  supercronic job — the agent and the cluster keep running.

## [0.1.0] - 2026-11-18

### Added

- Server and agent docker build contexts, extracted from `../docker-backup`.
- `build.sh`: builds `mreil/kopia-server` and `mreil/kopia-agent`, tagged
  with the repo `VERSION` by default (`--tag`, `--server-image`,
  `--agent-image` overrides, `--push` to publish).
- `versions.env`: pinned upstream versions (`KOPIA_VERSION`, docker-gen,
  yq, supercronic) used as build args.
- `test.sh`: builds test-local images, then runs the robot suites in one
  call — `test/image.robot` (structural image checks) plus
  `test/kopia.robot` (snapshot + byte-identical restore against the
  `docker-backup` server stack).

### Changed

- `BUILD_DATE` stamp (`ARG` + `ENV`) moved after all build layers in both
  Dockerfiles, so a new day reuses the layer cache.
