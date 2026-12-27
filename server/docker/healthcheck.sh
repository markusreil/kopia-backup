#!/bin/sh
# Healthy when kopia's HTTPS API answers: 401 with basic auth on (default),
# 200 when disabled (KOPIA_DISABLE_BASIC_AUTH=true), anything else fails.
set -eu
code=$(curl -sk --max-time 4 -o /dev/null -w '%{http_code}' https://127.0.0.1:51515/)
case "$code" in
  200 | 401) exit 0 ;;
  *)
    echo "kopia server returned HTTP $code" >&2
    exit 1
    ;;
esac
