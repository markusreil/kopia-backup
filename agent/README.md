# agent

Per-project backup agent: docker-gen renders the backend-agnostic volume
list from the local daemon, and the snapshot loop backs every listed
volume up to the central kopia server. Deploy one agent in each Compose
project whose volumes should be backed up; every agent on a Docker host
shares that host's kopia identity.

## Build

`FROM kopia/kopia:${KOPIA_VERSION}` plus the `docker-gen`, `yq`, and
`supercronic` binaries (pinned via `DOCKER_GEN_VERSION` / `YQ_VERSION` /
`SUPERCRONIC_VERSION` build args, amd64; the supercronic sha1 is pinned
via `SUPERCRONIC_SHA1SUM`). `BASE_IMAGE` records the upstream image;
`BUILD_DATE` is stamped at build time. No docker-cli: nothing is
restarted, files are re-read.

## Behaviour

The entrypoint connects to the server once (guarded by the config file, so
recreates reconnect), starts docker-gen in the background, then `exec`s
supercronic as PID 1. docker-gen renders two files from container labels:
`/state/volumes.yaml` (the backend-agnostic list, kept for visibility)
and `/state/crontab` — one `<schedule> snapshot-volume ...` line per
volume — which supercronic serves. Each volume must be mounted explicitly
read-only in the agent by the consuming compose file, at any destination:
the template resolves the agent's own mounts from Docker metadata (the
container labeled `com.mreil.backup-agent=true`, identified by its
container ID), so the local mount path does not matter. The agent only
renders volumes from containers in its own Compose project (when the
agent is part of one) and only volumes mounted in itself, so multiple
agents on one host do not duplicate each other's snapshots. The agent
never touches the host volume root.

`snapshot-volume` (in `PATH`, also handy for manual runs) takes
`--volume`, optional `--mount <local-path>` and `--source <kopia-path>`,
plus `--keep-<unit>=<N|inherit>` flags: it applies the kopia retention
policy to the snapshot source first — absent knobs arrive as `inherit`,
so removing a label resets it instead of leaving a stale value — then
runs `kopia snapshot create --override-source <source> <mount>`. The
snapshot source defaults to `/mnt/<runtime-volume-name>` (mirroring the
old fixed mount path), keeping repository paths and policies stable when
the agent local mount path changes; `backup.<id>.path` overrides it. It
skips cleanly when the volume is not mounted in the agent. Supercronic
logs every start, finish, and failure to the container log, and never
overlaps a still-running job. Timing is strictly schedule-driven: no
immediate first snapshot, and minutes missed while down are skipped, not
caught up.

Schedule changes (new labels, added containers) re-render the crontab
and `reload-crontab` (docker-gen `notifycmd`) sends `SIGUSR2` so
supercronic picks them up without a restart. A bad label fails the
`supercronic -test` gate at boot (fail fast); a bad schedule arriving
later is logged and that line never fires.

`kopia-auth` exec wrapper re-exports the persisted user password (root-only
file written by the entrypoint) so `docker compose exec` sessions can run
kopia commands; the entrypoint's own environment is not inherited by exec.

## Healthcheck

The image defines a Docker `HEALTHCHECK` (30s interval, 5s timeout, 60s
start period, 3 retries) running `healthcheck`: green once
`/tmp/backup-agent/supercronic-ready` and `/state/crontab` exist and both
`supercronic` and `docker-gen` processes are alive, red otherwise. It does
not contact the kopia server, so a healthy agent can still have failing
snapshots while the server is unreachable.

The healthcheck is informational: an `unhealthy` status does not stop,
restart, or fail the container or Compose stack. `restart: unless-stopped`
only reacts to the agent process exiting. Compose acts on health only when
a dependent service explicitly uses `depends_on` with
`condition: service_healthy` (to avoid that startup gate, use
`condition: service_started`). Restarting on an unhealthy agent requires an
external watchdog such as `autoheal` or an in-container supervisor. To opt
out of the check in Compose:

```yaml
services:
  agent:
    healthcheck:
      disable: true
```

## Labels

Volumes opt in per container; `<id>` matches a mount by exact Docker
volume name, Compose project-prefixed volume name (`<project>_<id>`, so
`backup.data.enabled` also matches `mystack_data`), full destination path
(`/<id>`), or destination basename:

- `backup.<id>.enabled=true` — the only required label.
- `backup.<id>.schedule` (optional) — cron-ish schedule for this volume,
  else `$AGENT_SCHEDULE`, else `@daily`.
- `backup.<id>.keep-<latest|hourly|daily|weekly|monthly|annual>`
  (optional) — retention count for this volume; absent knobs are passed
  as `inherit`, so removing a label resets the knob instead of leaving a
  stale value.
- `backup.<id>.path` (optional) — absolute kopia snapshot source path
  (default `/mnt/<runtime-volume-name>`), e.g. to keep the remote path
  stable across Compose project renames. Must be unique across volumes
  watched by one agent.

## Identity

kopia 0.22 has no username override flags, so identity is
`root@<container-hostname>`. `KOPIA_CLIENT_HOST` is the Docker host's
identity, shared by every project agent on that host: set each agent's
`hostname:` to `${KOPIA_CLIENT_HOST}` and provision the matching
`root@<docker-host>` user server-side. Multiple agents sharing that
identity still snapshot only their own project's mounted volumes.

## Security

Holds the Docker host's socket (local only, like the rsync generator)
and the kopia user password (root-only file). No storage credentials — those
live only on the server.

## Env vars (all required unless noted)

- `KOPIA_SERVER_URL` — e.g. `https://server:51515` on the backup network.
- `KOPIA_SERVER_FINGERPRINT` (optional) — from the server's
  `/repo/certs/fingerprint`; omit it to verify against the system CA store
  (e.g. a TLS-terminating proxy).
- `KOPIA_CLIENT_PASSWORD` — this Docker host's conduit user password.
- `AGENT_SCHEDULE` (optional, default `@daily`) — default cron expression
  for volumes with no `backup.<id>.schedule` label, read from the
  environment by the crontab template. 5-field cron plus `@hourly`,
  `@daily`, `@weekly`, `@monthly`, `@yearly` — supercronic has no
  `@minutely`/`@midnight` (use `* * * * *` / `@daily`).
- `DOCKER_HOST` — local socket path, e.g. `unix:///tmp/docker.sock`
  (must match where the socket is mounted).
