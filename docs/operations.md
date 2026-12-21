# Operating agora

How to install, configure, upgrade, back up and monitor an agora server. The design behind it is
in [design.md](design.md) §9; the API in [openapi.yaml](openapi.yaml).

agora is one binary, `agora`. `agora serve` runs the API, the world actors and the web UI (the
built `web/dist`, from `server.uiDir`). It keeps everything in one SQLite database and speaks
plain HTTP on `127.0.0.1:8080`, behind a reverse proxy that terminates TLS. Prometheus metrics
have their own listener (`127.0.0.1:9464`), which is not proxied.

| Path | Content |
|---|---|
| `flake.nix`, `nix/` | Nix packages, the NixOS module `services.agora`, the NixOS VM test |
| `Dockerfile`, `deploy/docker/` | the container image and its configuration |
| `deploy/compose/` | agora behind Caddy with Docker Compose |
| `deploy/nginx/`, `deploy/caddy/` | reverse-proxy configurations for a server on the host |
| `tools/container-test.sh` | the container test (CI) |

Every release (a tag `vX.Y.Z`) publishes a tarball with the binary and the UI
(`agora-X.Y.Z-linux-x86_64.tar.gz`, built in the same way as the image) and the image
`ghcr.io/chrisflav/agora:X.Y.Z` (`latest` for the newest release).

## Install

### NixOS

The flake provides the package and the module. In the flake of the host:

```nix
{
  inputs.agora.url = "github:chrisflav/agora/v0.1.0"; # a release tag, or a commit
  # inputs.agora.inputs.nixpkgs.follows = "nixpkgs";  # optional; the package is tested with agora's pin

  outputs = { nixpkgs, agora, sops-nix, ... }: {
    nixosConfigurations.host = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [ agora.nixosModules.default sops-nix.nixosModules.sops ./configuration.nix ];
    };
  };
}
```

and in `configuration.nix`:

```nix
{ config, ... }: {
  services.agora = {
    enable = true;
    # rendered to /nix/store/…-agora.toml: no secrets here
    settings = {
      server.publicUrl = "https://agora.example.org";
      auth.registration = "approval";
      auth.admins = [ "christian" ];
      auth.oidc = {
        issuer = "https://pyle.example.org";
        clientId = "agora";
        displayName = "pyle";
      };
    };
    # a root-only file is fine: systemd hands the service a copy (LoadCredential)
    oidcClientSecretFile = config.sops.secrets.agora-oidc-client-secret.path;
    # backup = { startAt = "hourly"; keepHourly = 48; keepDaily = 30; directory = "/var/backup/agora"; };
  };
  sops.secrets.agora-oidc-client-secret = { };

  services.nginx = {
    enable = true;
    recommendedTlsSettings = true;
    virtualHosts."agora.example.org" = {
      enableACME = true;
      forceSSL = true;
      locations."/" = {
        proxyPass = "http://127.0.0.1:8080";
        recommendedProxySettings = true;
      };
      # Server-Sent Events: no buffering, long timeouts (see "Reverse proxy")
      locations."~ ^/api/v1/worlds/[^/]+/stream$" = {
        proxyPass = "http://127.0.0.1:8080";
        recommendedProxySettings = true;
        extraConfig = ''
          proxy_buffering off;
          proxy_cache off;
          proxy_read_timeout 1h;
          proxy_send_timeout 1h;
        '';
      };
    };
  };
  security.acme.defaults.email = "admin@example.org";
  security.acme.acceptTerms = true;
  networking.firewall.allowedTCPPorts = [ 80 443 ];
}
```

What the module does:

- **`agora.service`** runs `agora serve` as the system user `agora` with its state in
  `/var/lib/agora` (the database `agora.sqlite`), hardened by systemd (`ProtectSystem=strict`,
  `NoNewPrivileges`, `PrivateUsers`, `PrivateDevices`, no capabilities, a system-call filter,
  `MemoryDenyWriteExecute`, address families `AF_INET`/`AF_INET6`/`AF_UNIX` only; see
  `systemd-analyze security agora.service`). It is started only once `GET /api/v1/health` answers
  `200` (`healthCheck.timeout`, 120 s), and restarted when it fails.
- **`agora-backup.timer`** runs `agora backup` hourly (`backup.startAt`) into `/var/backup/agora`
  and keeps the newest 48 backups plus the newest backup of each of the last 30 days
  (`backup.keepHourly`, `backup.keepDaily`).
- **`agora-manage`** runs the command line as the service user with the service's configuration:
  `sudo agora-manage create-admin christian`, `sudo agora-manage verify-world season-1`, …
- **`agora-restore <file>`** restores a backup (see "Backup and restore").

Settings are the keys of the configuration file (design.md §9.2), as Nix attributes; the module
sets `server.listen` (`127.0.0.1:8080`), `server.uiDir` (the UI of the package) and
`database.path` (`/var/lib/agora/agora.sqlite`, which must stay below `/var/lib/agora`). Unknown
keys are an error of the server, which then does not start.

### Docker

The image runs `agora serve --config /etc/agora/agora.toml` as the user `agora` (uid 10001) and
keeps its database in the volume `/var/lib/agora`. Its configuration
([deploy/docker/agora.toml](../deploy/docker/agora.toml)) listens on `0.0.0.0:8080` inside the
container; mount your own over it. The image has a `HEALTHCHECK` on `/api/v1/health`.

```sh
docker volume create agora-data
docker run -d --name agora --restart unless-stopped \
  -p 127.0.0.1:8080:8080 \
  -v agora-data:/var/lib/agora \
  -v /etc/agora/agora.toml:/etc/agora/agora.toml:ro \
  ghcr.io/chrisflav/agora:0.1.0
docker exec agora agora create-admin --config /etc/agora/agora.toml christian
```

With a reverse proxy on the host, agora sees the proxy's connections coming from the Docker
bridge's gateway (usually `172.17.0.1`), so that is the address for `server.trustedProxies`.
[deploy/compose/](../deploy/compose/) runs agora behind Caddy with Docker Compose, Caddy at a fixed
address of the compose network which the configuration trusts.

To build the image yourself: `docker build -t agora .` (the build fetches the Lean toolchain of
`lean-toolchain` and the npm packages of `web/package-lock.json`; it needs no other setup).

### Other Linux systems

Unpack the release tarball (e.g. to `/opt/agora`); the binary needs only the C library. Set
`server.uiDir = "/opt/agora/share/agora/ui"` and run `/opt/agora/bin/agora serve --config
/etc/agora/agora.toml` as an unprivileged user with a systemd unit; `nix/module.nix` shows the
hardening options worth copying. To build from source: `lake build agora` (with the toolchain of
`lean-toolchain`, via elan, and a C compiler as `cc`), and `npm ci && npm run build` in `web/`.

### What the builds pin

- **Nix**: nixpkgs by `flake.lock`, the Lean toolchain by the checksum of its release archive
  (`nix/lean-toolchain.nix`, which must match `lean-toolchain`), the npm packages by
  `web/package-lock.json`. The Lake dependencies (leansqlite) are fetched by the git revision in
  `lake-manifest.json`: a SHA-1 commit id, which is weaker than the SHA-256 checksums of the rest.
- **Docker**: the base images and the Dockerfile frontend (`docker/dockerfile:1`) by digest, the
  Lean toolchain by checksum, npm by `web/package-lock.json`, the Lake dependencies by git
  revision as above. The Debian packages (`ca-certificates`, `tini`, and the build stage's `git`,
  `libc6-dev`, …) are installed from the current Debian archive of the pinned base image, not at
  fixed versions, so an image built later is not bit-for-bit the same.
- **Release tarball**: built from the image's `bundle` stage as a deterministic archive (sorted
  names, numeric owners, the tagged commit's time as every file's time).

## Configure

The configuration file is TOML, described with all keys and defaults in design.md §9.2; unknown
keys and invalid values stop the server with a message naming the key. The keys that matter for
a deployment:

| Key | |
|---|---|
| `server.listen` | the API/UI listener, IPv4 `address:port` |
| `server.publicUrl` | the URL users see (`https://…`); the OIDC redirect URI and the CSRF origin check are built from it, and with `https` the server sends `Strict-Transport-Security` |
| `server.uiDir` | the built web UI; without `index.html` there, only the API is served |
| `server.trustedProxies` | the addresses whose `X-Forwarded-For` is believed (see "Reverse proxy") |
| `database.path` | the SQLite database (with `-wal` and `-shm` files next to it) |
| `auth.registration` | `open`, `approval` (accounts wait for an admin) or `closed` |
| `auth.admins` | handles that are admins, once created with `agora create-admin` |
| `metrics.listen` | the Prometheus listener; `""` disables it |
| `log.level` | `debug`, `info`, `warn` or `error` |

**The first admin.** Admin handles cannot be registered through the API. Create the account on
the command line, list it in `auth.admins`, and give it a password (or log in with OIDC and link
the identity):

```sh
agora create-admin --config /etc/agora/agora.toml christian
printf '%s\n' 'a long passphrase' | agora owner password --config /etc/agora/agora.toml christian
```

(On NixOS: `sudo agora-manage create-admin christian`, `sudo agora-manage owner password
christian`, the password on standard input.) Worlds are then created in the admin area of the UI
or with `agora world create --file <world.json>`.

### OIDC login with pyle

1. Register agora as a client at pyle (confidential client, authorization code flow) with the
   redirect URI `<publicUrl>/api/v1/auth/oidc/callback`, e.g.
   `https://agora.example.org/api/v1/auth/oidc/callback`, and the scopes `openid profile email`.
2. Put the client secret in a file only agora can read (NixOS: a sops-nix or agenix secret named
   by `services.agora.oidcClientSecretFile`; Docker: a compose secret or a mounted file, readable
   by uid 10001). It never goes into the configuration itself.
3. Configure it:

   ```toml
   [auth.oidc]
   issuer = "https://pyle.example.org"     # https; http only on the loopback interface
   clientId = "agora"
   clientSecretFile = "/run/secrets/oidc-client-secret"
   displayName = "pyle"                     # the name on the login button
   # caFile = "/etc/agora/pyle-ca.pem"      # only for a provider with a private CA
   ```

The server fetches the provider's discovery document and keys over TLS, trusting `caFile`, else
`SSL_CERT_FILE` (set to the system bundle by the module and the image), else the usual system
locations. A new OIDC user gets an account according to `auth.registration`.

## Reverse proxy

agora speaks plain HTTP; a proxy on the same host (or the same container network) terminates
TLS. [deploy/nginx/agora.conf](../deploy/nginx/agora.conf) and
[deploy/caddy/Caddyfile](../deploy/caddy/Caddyfile) are complete examples. What matters:

- **Event streams.** `GET /api/v1/worlds/{worldId}/stream` is a Server-Sent Events stream that
  stays open for hours. The proxy must not buffer it (nginx: `proxy_buffering off`; Caddy:
  `flush_interval -1`) and must not cut it while idle: the server sends a comment line every
  second and a heartbeat event every 15 s, so any read timeout above a minute works; the examples
  use an hour. Response compression in the proxy would buffer the stream too.
- **Client addresses.** Rate limits and the stream limits are per client address. agora believes
  `X-Forwarded-For` only from the addresses in `server.trustedProxies` (default `["127.0.0.1",
  "::1"]`) and then takes its **last** entry, which is the client as the proxy saw it (nginx:
  `$proxy_add_x_forwarded_for`; Caddy sets it by default). If the proxy's address is not listed,
  every request seems to come from the proxy, and all users share one rate limit.
- **Request bodies** above 64 KiB are refused by agora anyway; the proxy may refuse them earlier.
- **Metrics** (`metrics.listen`) stay unproxied; scrape them on the host or the container network.

## Upgrade

1. Read the release notes, in particular for a **new event version** (below).
2. Back up (`agora backup`, or `systemctl start agora-backup` on NixOS).
3. Replace the binary (NixOS: update the flake input and switch; Docker: pull the new tag and
   recreate the container; tarball: unpack the new release and restart).
4. Database migrations are applied when the server starts (also by `agora migrate`). They only
   go forward: to go back to the previous release, restore the backup of step 2 with it.

**The event version.** Every event in the log carries the engine's rules version `v` (design.md
§5.5): it changes when a new engine would decide the same commands differently, e.g. when rules
or house agents change. A world's log is replayed and its commands re-decided, so a world whose
events carry another version cannot be continued by the new engine: **the server refuses to
start** while the database holds such a world (the error names the world and both versions).
Worlds that have no events yet (scheduled ones) are not affected. Which versions a database holds:

```sh
sqlite3 /var/lib/agora/agora.sqlite 'SELECT world_id, MIN(v), MAX(v) FROM events GROUP BY world_id'
```

Before upgrading to a release with a new event version, either let the running seasons end and
keep them on an instance of the old release (its own database, e.g. a copy, as an archive), then
start the new release on a fresh database; or remove the old worlds from the copy the new
release runs on. Releases that keep the event version continue every world.

## Backup and restore

`agora backup --config <file> --to <new file>` writes a consistent copy of the database with
SQLite's `VACUUM INTO` while the server runs (design.md §9.4). Back up hourly and copy the
backups off the host (restic, borg, …).

- **NixOS**: `agora-backup.timer`, see above. `systemctl start agora-backup` backs up now;
  `journalctl -u agora-backup` shows the runs.
- **Docker**: back up into the container's `/tmp`, not into the data volume, copy the file into a
  directory on the host that only you can read, and delete it in the container. The backups contain
  the password and token hashes, so keep them private (`umask 077`). For example, from a cron job
  on the host:

  ```sh
  umask 077
  mkdir -p /var/backup/agora
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  docker exec agora sh -c "umask 077 && agora backup --config /etc/agora/agora.toml --to /tmp/agora-$stamp.sqlite"
  docker cp "agora:/tmp/agora-$stamp.sqlite" /var/backup/agora/
  docker exec agora rm -f "/tmp/agora-$stamp.sqlite"
  ```

**Restore**: stop the server, move the database aside **together with its `-wal` and `-shm`
files**, put the backup in its place, start. The `-wal` file belongs to the replaced database: the
server does not checkpoint it on stop, so it can hold that database's newest commits, and next to
the restored database it would corrupt it. Worlds resume from their latest snapshot and events;
what fell due while the server was down happens once, at the time the server is back (design.md
§9.4).

- **NixOS**: `sudo agora-restore /var/backup/agora/agora-20270104T120000Z.sqlite`. It stops
  `agora-backup.timer` for the duration and keeps the replaced database, with its `-wal` and
  `-shm` files, next to it as `agora.sqlite.before-restore-<time>`.
- **Docker**: the backup goes in through standard input, so the container (uid 10001) writes it
  with its own owner and mode 0640:

  ```sh
  docker stop agora
  docker run --rm -i -v agora-data:/var/lib/agora --entrypoint sh ghcr.io/chrisflav/agora:0.1.0 -c '
    set -e; umask 027; cd /var/lib/agora
    kept=agora.sqlite.before-restore-$(date -u +%Y%m%dT%H%M%SZ)
    for s in "" -wal -shm; do if [ -e "agora.sqlite$s" ]; then mv "agora.sqlite$s" "$kept$s"; fi; done
    cat > agora.sqlite' < /var/backup/agora/agora-20270104T120000Z.sqlite
  docker start agora
  ```

Then check the worlds: `agora verify-world --config … <worldId>` replays a world from its first
event and compares it with its snapshots and stored commands.

## Monitoring

- **Health**: `GET /api/v1/health` answers `200` with `{status: "ok", version, database,
  worlds, sandboxes}` while the database answers and every open world has processed its last
  deadline within 5 s, and `503` naming the failing part otherwise (design.md §9.3). The systemd
  start-up check and the container `HEALTHCHECK` use it; so should external monitoring.
- **Metrics**: Prometheus text on `http://<metrics.listen>/metrics`:
  `agora_http_requests_total` and `agora_http_request_duration_ms_sum` (by route template, method
  and status), `agora_rate_limited_total`, `agora_sse_connections`, and per world
  `agora_world_seq`, `agora_world_lag_ms` (how far the world is behind its next deadline) and
  `agora_world_orders_open`. Alert on `agora_world_lag_ms` above a few seconds and on a growing
  rate of `5xx` statuses.
- **Logs**: JSON lines on stderr (`journalctl -u agora`, `docker logs agora`) with time, level,
  message, request id, principal id, route, status and latency; never secrets, tokens or
  request bodies.

## Troubleshooting

| Symptom | Cause and remedy |
|---|---|
| The server exits with `unknown key '…'` or `'…' must be …` | The configuration file is checked strictly; fix the key named. On NixOS the key comes from `services.agora.settings`. |
| `world … was recorded with event version …` at startup | The database holds a world of another engine version; see "Upgrade". |
| The server exits at startup with an address in use | Another server (or a second agora on the same database) has the port. A second agora on the same database fails here on purpose, before it touches any world. |
| `/` answers `404` with a problem document, the API works | `server.uiDir` has no `index.html`. |
| Live updates in the UI arrive late or in bursts | The proxy buffers the event stream; see "Reverse proxy". |
| Many users hit rate limits at once; the activity log shows the proxy's address | `server.trustedProxies` does not contain the proxy's address as agora sees it (with Docker: the bridge gateway or the proxy container's address). |
| OIDC login fails with `tls: no trusted certificates found` or a certificate error | Set `auth.oidc.caFile`, or `SSL_CERT_FILE` to a CA bundle. |
| OIDC login fails at the provider with a redirect URI mismatch | The client's redirect URI must be exactly `<server.publicUrl>/api/v1/auth/oidc/callback`. |
| Logins from the UI answer `403 csrf_failed` | `server.publicUrl` is not the URL in the browser's address bar (scheme, host and port must match). |
| `/api/v1/health` answers `503` with a world's `lagMs` | The world's actor is behind; look at the log for errors of that world and at the host's load. |
| `agora backup` says the target exists | It never overwrites; choose a new file name. |
| `agora-manage` reports `runuser: may not be used by non-root users` | Run it with `sudo`. |
