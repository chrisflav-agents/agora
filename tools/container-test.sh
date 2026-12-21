#!/usr/bin/env bash
# The container test of the deployment (docs/design.md §11, row 7; docs/operations.md): the image
# serves the UI and the API, becomes healthy, survives a restart and comes back from a backup made
# with `agora backup`, restored as docs/operations.md describes.
#
#   docker build -t agora:test . && tools/container-test.sh agora:test
set -euo pipefail

image=${1:?usage: container-test.sh <image>}
name=agora-test-$$
volume=agora-test-$$
port=${AGORA_TEST_PORT:-18080}
api=http://127.0.0.1:$port
work=$(mktemp -d)
config=/etc/agora/agora.toml

cleanup() {
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker volume rm "$volume" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  docker logs "$name" >&2 || true
  exit 1
}

start() {
  docker run -d --name "$name" -p "127.0.0.1:$port:8080" -v "$volume:/var/lib/agora" "$image" >/dev/null
}

# the HEALTHCHECK of the image (GET /api/v1/health) must report healthy
wait_healthy() {
  for _ in $(seq 120); do
    case "$(docker inspect -f '{{.State.Health.Status}}' "$name")" in
      healthy) return 0 ;;
      unhealthy) fail "the container is unhealthy" ;;
    esac
    sleep 1
  done
  fail "the container did not become healthy"
}

worlds() {
  curl -fsS "$api/api/v1/worlds" | python3 -c 'import json, sys; print(",".join(sorted(w["id"] for w in json.load(sys.stdin)["items"])))'
}

# `agora world create` in the running container; the server picks the world up within two seconds
create_world() {
  printf '{"id": "%s", "name": "World %s", "kind": "public", "config": {"startsAt": "2030-01-07T00:00:00.000Z", "endsAt": "2030-02-07T00:00:00.000Z"}}' "$1" "$1" \
    | docker exec -i "$name" sh -c "cat > /tmp/$1.json && agora world create --config $config --file /tmp/$1.json" >/dev/null
}

wait_worlds() {
  for _ in $(seq 20); do
    [ "$(worlds)" = "$1" ] && return 0
    sleep 0.5
  done
  fail "worlds are '$(worlds)', expected '$1'"
}

echo "== start"
start
wait_healthy
[ "$(docker exec "$name" id -u)" != 0 ] || fail "the server runs as root"
curl -fsS "$api/api/v1/health" | python3 -c 'import json, sys; h = json.load(sys.stdin); assert h["status"] == "ok" and h["database"] == "ok", h'

echo "== the UI"
index=$(curl -fsS "$api/")
grep -q 'name="agora-config"' <<<"$index" || fail "index.html is not served"
! grep -q '__AGORA_CONFIG__' <<<"$index" || fail "the configuration placeholder was not filled in"
asset=$(grep -o '/assets/[^"]*\.js' <<<"$index" | head -n1)
[ -n "$asset" ] || fail "index.html names no script"
curl -fsS -D - -o /dev/null "$api$asset" | grep -qi 'cache-control: public, max-age=31536000, immutable' || fail "$asset is not served as an immutable asset"
curl -fsS "$api/worlds/anything" | grep -q agora-config || fail "a client-side route does not get index.html"

echo "== the API"
[ "$(worlds)" = "" ] || fail "a fresh database has worlds"
[ "$(curl -s -o /dev/null -w '%{http_code}' "$api/api/v1/me")" = 401 ] || fail "/api/v1/me without a token is not 401"
create_world before
wait_worlds before

echo "== backup"
# as docs/operations.md does it: into the container's /tmp, out with `docker cp`, deleted in there
docker exec "$name" sh -c "umask 077 && agora backup --config $config --to /tmp/backup.sqlite"
docker cp "$name:/tmp/backup.sqlite" "$work/backup.sqlite"
docker exec "$name" rm -f /tmp/backup.sqlite
[ "$(stat -c %a "$work/backup.sqlite")" = 600 ] || fail "the backup is not private: $(stat -c %a "$work/backup.sqlite")"
create_world after
wait_worlds after,before

echo "== restart"
docker restart "$name" >/dev/null
wait_healthy
[ "$(worlds)" = after,before ] || fail "the worlds changed across a restart: $(worlds)"

echo "== restore"
# the server ends on docker stop's SIGTERM (through tini), not on the SIGKILL 10 s later
t0=$(date +%s)
docker stop "$name" >/dev/null
[ $(($(date +%s) - t0)) -lt 8 ] || fail "the container did not stop on SIGTERM"
# as docs/operations.md does it: the replaced database moves aside with its -wal and -shm, the
# backup comes in through standard input
docker run --rm -i -v "$volume:/var/lib/agora" --entrypoint sh "$image" -c '
  set -e; umask 027; cd /var/lib/agora
  kept=agora.sqlite.before-restore-$(date -u +%Y%m%dT%H%M%SZ)
  for s in "" -wal -shm; do if [ -e "agora.sqlite$s" ]; then mv "agora.sqlite$s" "$kept$s"; fi; done
  cat > agora.sqlite' <"$work/backup.sqlite"
docker run --rm -v "$volume:/var/lib/agora" --entrypoint sh "$image" -c \
  'ls agora.sqlite.before-restore-* >/dev/null && [ "$(stat -c %a agora.sqlite)" = 640 ]' \
  || fail "the replaced database was not kept, or the restored one has the wrong mode"
docker start "$name" >/dev/null
wait_healthy
[ "$(worlds)" = before ] || fail "the restored database has the worlds '$(worlds)'"
docker exec "$name" agora verify-world --config "$config" before
curl -fsS "$api/" | grep -q 'name="agora-config"' || fail "index.html is not served after the restore"

echo "container test passed"
