#!/bin/bash
# The container health check (docs/design.md §9.3): GET /api/v1/health on the API listener must
# answer 200. Plain bash, so the runtime image needs no HTTP client.
set -eu
port="${AGORA_HEALTH_PORT:-8080}"
exec 3<>"/dev/tcp/127.0.0.1/${port}"
printf 'GET /api/v1/health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n' >&3
read -r -t 5 _ status _ <&3
[ "$status" = 200 ]
