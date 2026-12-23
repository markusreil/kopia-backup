#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

ROOT="$(pwd)"

export SERVER_IMAGE="kopia-server-under-test:local"
export AGENT_IMAGE="kopia-agent-under-test:local"
# Isolate test stacks from any deployed kopia-backup/web-proxy networks.
export KOPIA_NETWORK="kopia-under-test-net"
export WEB_PROXY_NETWORK="kopia-under-test-web"

./build.sh --server-image "${SERVER_IMAGE}" --agent-image "${AGENT_IMAGE}"
robot -d test/out \
  --variable "ROOT:${ROOT}" \
  test/image.robot test/proxy.robot test/kopia.robot
