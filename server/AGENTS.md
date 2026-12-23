# AGENTS.md

Working rules for the server compose deployment (files at the repo root).

- `.env` is hidden and never tracked; `env.example` is the tracked source of
  shape. Every required var uses `${VAR:?...}` so
  `docker compose config` fails fast.
- No `container_name:`; `restart: unless-stopped`.
- Named volumes for all state; no bind mounts.
- No `ports:`; the server UI opts into ingress via `caddy-docker-proxy`
  labels (`caddy`, `caddy.reverse_proxy`, `caddy.tls` via `KOPIA_CADDY_TLS`
  defaulting to `internal`) on the proxy's external network, with Homepage
  labels. Clients bypass the proxy and use the backup network directly.
- Server image is built and published from this repo; the compose files
  here only run it.
- This compose project is the central deployment (own file, own `.env`).
  It attaches only to the proxy's external network; agents connect through
  the public proxy interface, not a shared backup network.
- Verify with `docker compose config` (include the NFS overlay with NFS vars
  set when it changes).
- Details live in `README.md` and `server/README.md` — keep them in sync.
