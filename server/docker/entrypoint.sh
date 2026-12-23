#!/bin/sh
# First start creates the repository, a self-signed TLS cert (persisted in
# the repo volume), and the client conduit user; restarts reuse all three.
# Prints the cert fingerprint for client clusters to pin in their .env.
# KOPIA_DISABLE_TLS=true serves plain HTTP for a TLS-terminating proxy.
set -eu

export KOPIA_PASSWORD="${KOPIA_REPOSITORY_PASSWORD:?KOPIA_REPOSITORY_PASSWORD not set}"
REPO=/repo
CERT_DIR="$REPO/certs"
CERT="$CERT_DIR/kopia.cert"
KEY="$CERT_DIR/kopia.key"
FP_FILE="$CERT_DIR/fingerprint"

mkdir -p "$REPO"

if [ ! -f "$REPO/kopia.repository.f" ]; then
  kopia repository create filesystem --path "$REPO"
fi
kopia repository status >/dev/null 2>&1 \
  || kopia repository connect filesystem --path "$REPO"

kopia server users add "${KOPIA_CLIENT_USER:?}@${KOPIA_CLIENT_HOST:?}" \
  --user-password "${KOPIA_CLIENT_PASSWORD:?KOPIA_CLIENT_PASSWORD not set}" 2>/dev/null \
  || echo "[server] client user exists, keeping stored password"

if [ "${KOPIA_DISABLE_TLS:-false}" = "true" ]; then
  echo "[server] TLS disabled - expecting a TLS-terminating proxy in front"
  rm -f "$FP_FILE"
  set -- --address http://0.0.0.0:51515 --insecure
else
  mkdir -p "$CERT_DIR"
  if [ ! -f "$CERT" ]; then
    openssl req -x509 -newkey rsa:4096 -nodes \
      -keyout "$KEY" -out "$CERT" -days 3650 \
      -subj "/CN=kopia-server" >/dev/null 2>&1
  fi
  openssl x509 -in "$CERT" -noout -fingerprint -sha256 \
    | cut -d= -f2 | tr -d : | tr 'A-Z' 'a-z' > "$FP_FILE"
  echo "[server] cert fingerprint: $(cat "$FP_FILE")"
  set -- --address 0.0.0.0:51515 --tls-cert-file "$CERT" --tls-key-file "$KEY"
fi

if [ "${KOPIA_DISABLE_BASIC_AUTH:-false}" = "true" ]; then
  echo "[server] WARNING: basic auth disabled - anyone reaching :51515 has full access"
  # In kopia 0.22, --without-password (hidden) disables HTTP basic auth but
  # is refused unless --insecure is also passed. --insecure only permits
  # insecure server configurations; TLS still uses the cert/key above.
  if [ "${KOPIA_DISABLE_TLS:-false}" = "true" ]; then
    set -- "$@" --without-password
  else
    set -- "$@" --without-password --insecure
  fi
  exec kopia server start "$@"
fi

exec kopia server start "$@" \
  --server-username "${KOPIA_SERVER_USER:?KOPIA_SERVER_USER not set}" \
  --server-password "${KOPIA_SERVER_PASSWORD:?KOPIA_SERVER_PASSWORD not set}" \
  --server-control-username "${KOPIA_SERVER_USER:?KOPIA_SERVER_USER not set}" \
  --server-control-password "${KOPIA_SERVER_PASSWORD:?KOPIA_SERVER_PASSWORD not set}"

