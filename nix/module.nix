# The NixOS module `services.agora` (docs/design.md §9.6, docs/operations.md).
{self}: {
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkOption mkEnableOption mkIf types literalExpression;
  cfg = config.services.agora;
  settingsFormat = pkgs.formats.toml {};

  user = "agora";
  stateDir = "/var/lib/agora";
  credentialsDir = "/run/credentials/agora.service";

  # TOML has no null: unset optional tables (auth.oidc) are left out
  configFile = settingsFormat.generate "agora.toml" (lib.filterAttrsRecursive (_: v: v != null) cfg.settings);
  agora = "${cfg.package}/bin/agora";
  listen = cfg.settings.server.listen;

  # The command line of agora as the service user, with the service's configuration.
  manage = pkgs.writeShellScriptBin "agora-manage" ''
    set -eu
    if [ "$#" -eq 0 ] || [ "$1" = --version ]; then exec ${agora} --version; fi
    exec ${pkgs.util-linux}/bin/runuser -u ${user} -- ${agora} "$@" --config ${configFile}
  '';

  # Recovery (docs/design.md §9.4): stop the server and the backups, move the database aside, copy
  # the backup into place, start again. The database is moved with its write-ahead log: the server
  # does not checkpoint on stop, so the newest commits of the kept copy can still be in `-wal`, and
  # the restored database must not pick up a log that is not its own.
  restore = pkgs.writeShellScriptBin "agora-restore" ''
    set -eu
    if [ "$#" -ne 1 ] || [ ! -f "$1" ]; then
      echo "usage: agora-restore <backup file>" >&2
      exit 2
    fi
    systemctl=${pkgs.systemd}/bin/systemctl
    db=${lib.escapeShellArg cfg.settings.database.path}
    kept="$db.before-restore-$(date -u +%Y%m%dT%H%M%SZ)"
    ${lib.optionalString cfg.backup.enable ''
      # a backup must not open (and so create) the database while it is moved aside
      $systemctl stop agora-backup.timer agora-backup.service
      trap '$systemctl start agora-backup.timer' EXIT
    ''}
    $systemctl stop agora.service
    for suffix in "" -wal -shm; do
      if [ -e "$db$suffix" ]; then
        mv "$db$suffix" "$kept$suffix"
      fi
    done
    install -o ${user} -g ${user} -m 0640 "$1" "$db"
    $systemctl start agora.service
    if [ -e "$kept" ]; then echo "the previous database is kept as $kept (with its -wal, if any)"; fi
    echo "restored $1; check the worlds with: agora-manage verify-world <worldId>"
  '';

  # Waits until GET /api/v1/health answers 200: the service is started only when it is healthy.
  healthCheck = pkgs.writeShellScript "agora-health-check" ''
    for _ in $(seq ${toString cfg.healthCheck.timeout}); do
      if ${pkgs.curl}/bin/curl -fsS -o /dev/null --max-time 5 http://${listen}/api/v1/health; then
        exit 0
      fi
      sleep 1
    done
    echo "agora: /api/v1/health did not answer 200 within ${toString cfg.healthCheck.timeout} s" >&2
    exit 1
  '';

  # An online backup with `agora backup` (VACUUM INTO), then the retention of backup.keepHourly
  # newest copies plus the newest copy of each of the backup.keepDaily latest days.
  backupScript = pkgs.writeShellScript "agora-backup" ''
    set -euo pipefail
    dir=${lib.escapeShellArg cfg.backup.directory}
    stamp=$(date -u +%Y%m%dT%H%M%SZ)
    tmp="$dir/.agora-$stamp.sqlite.partial"
    # a failed or killed run leaves no partial copy behind, and none of an earlier one survives
    trap 'rm -f "$tmp"' EXIT
    rm -f "$dir"/.agora-*.sqlite.partial
    if [ -e "$dir/agora-$stamp.sqlite" ]; then
      echo "$dir/agora-$stamp.sqlite exists" >&2
      exit 1
    fi
    ${agora} backup --config ${configFile} --to "$tmp"
    mv "$tmp" "$dir/agora-$stamp.sqlite"
    echo "backup written to $dir/agora-$stamp.sqlite"

    cd "$dir"
    shopt -s nullglob
    files=(agora-*.sqlite)
    declare -A keep=()
    n=0
    lastDay=""
    nDays=0
    # newest first: the names sort by time
    for f in $(printf '%s\n' "''${files[@]}" | sort -r); do
      n=$((n + 1))
      if [ "$n" -le ${toString cfg.backup.keepHourly} ]; then keep[$f]=1; fi
      day=''${f:6:8}
      if [ "$day" != "$lastDay" ]; then
        lastDay=$day
        nDays=$((nDays + 1))
        if [ "$nDays" -le ${toString cfg.backup.keepDaily} ]; then keep[$f]=1; fi
      fi
    done
    for f in "''${files[@]}"; do
      if [ -z "''${keep[$f]:-}" ]; then
        rm -f -- "$f"
        echo "removed old backup $f"
      fi
    done
  '';

  hardening = {
    NoNewPrivileges = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    PrivateDevices = true;
    PrivateUsers = true;
    ProtectHostname = true;
    ProtectClock = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectProc = "invisible";
    ProcSubset = "pid";
    RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    RemoveIPC = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = ["@system-service" "~@privileged"];
    SystemCallErrorNumber = "EPERM";
    CapabilityBoundingSet = "";
    AmbientCapabilities = "";
    DevicePolicy = "closed";
    UMask = "0027";
  };
in {
  options.services.agora = {
    enable = mkEnableOption "the agora game server";

    package = mkOption {
      type = types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.agora;
      defaultText = literalExpression "agora.packages.\${system}.agora";
      description = "The agora package: the binary and the web UI at share/agora/ui.";
    };

    settings = mkOption {
      description = ''
        The configuration file (docs/design.md §9.2), as Nix attributes rendered to TOML. Unknown
        keys are an error of the server. It is world-readable in the Nix store, so it must not hold
        secrets: the OIDC client secret comes from {option}`services.agora.oidcClientSecretFile`.
      '';
      default = {};
      example = literalExpression ''
        {
          server.publicUrl = "https://agora.example.org";
          auth.admins = [ "christian" ];
          auth.oidc = {
            issuer = "https://pyle.example.org";
            clientId = "agora";
          };
        }
      '';
      type = types.submodule {
        freeformType = settingsFormat.type;
        options.server = mkOption {
          default = {};
          description = "The `[server]` table.";
          type = types.submodule {
            freeformType = settingsFormat.type;
            options = {
              listen = mkOption {
                type = types.str;
                default = "127.0.0.1:8080";
                description = "The address of the API and UI listener (IPv4 `address:port`); put a TLS-terminating reverse proxy in front.";
              };
              uiDir = mkOption {
                type = types.str;
                default = "${cfg.package}/share/agora/ui";
                defaultText = literalExpression ''"''${config.services.agora.package}/share/agora/ui"'';
                description = "The built web UI.";
              };
            };
          };
        };
        options.database = mkOption {
          default = {};
          description = "The `[database]` table.";
          type = types.submodule {
            freeformType = settingsFormat.type;
            options.path = mkOption {
              type = types.str;
              default = "${stateDir}/agora.sqlite";
              description = "The SQLite database; it must be below ${stateDir}, the only directory the service may write.";
            };
          };
        };
        options.auth = mkOption {
          default = {};
          description = "The `[auth]` table.";
          type = types.submodule {
            freeformType = settingsFormat.type;
            options.oidc = mkOption {
              default = null;
              description = "The `[auth.oidc]` table (login with an OpenID Connect provider such as pyle); `clientSecretFile` is set from {option}`services.agora.oidcClientSecretFile`.";
              type = types.nullOr (types.submodule {
                freeformType = settingsFormat.type;
              });
            };
          };
        };
      };
    };

    oidcClientSecretFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "/run/secrets/agora-oidc-client-secret";
      description = ''
        A file with the OIDC client secret, e.g. a sops-nix or agenix secret. It may be readable by
        root only: systemd hands a copy to the service as a credential (`LoadCredential`), and
        `auth.oidc.clientSecretFile` names that copy. The secret never enters the Nix store.
      '';
    };

    healthCheck = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Whether the service counts as started only once GET /api/v1/health answers 200 (a failed start is restarted).";
      };
      timeout = mkOption {
        type = types.ints.positive;
        default = 120;
        description = "Seconds to wait for /api/v1/health at startup.";
      };
    };

    backup = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Whether to back up the database with `agora backup` on a timer.";
      };
      directory = mkOption {
        type = types.str;
        default = "/var/backup/agora";
        description = "Where the backups go (copy them off the host, e.g. with restic or borg).";
      };
      startAt = mkOption {
        type = types.str;
        default = "hourly";
        description = "When to back up (a systemd calendar expression).";
      };
      keepHourly = mkOption {
        type = types.ints.positive;
        default = 48;
        description = "How many of the newest backups to keep.";
      };
      keepDaily = mkOption {
        type = types.ints.unsigned;
        default = 30;
        description = "For how many of the latest days to keep the newest backup of the day as well.";
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.hasPrefix "${stateDir}/" cfg.settings.database.path;
        message = "services.agora.settings.database.path must be below ${stateDir}.";
      }
      {
        assertion = cfg.oidcClientSecretFile == null || (cfg.settings.auth.oidc != null && cfg.settings.auth.oidc ? issuer);
        message = "services.agora.oidcClientSecretFile is set, but settings.auth.oidc (issuer, clientId) is not.";
      }
      {
        assertion = cfg.settings.auth.oidc == null || cfg.settings.auth.oidc ? clientSecretFile;
        message = "services.agora.settings.auth.oidc needs services.agora.oidcClientSecretFile (or a clientSecretFile the agora user can read).";
      }
    ];

    services.agora.settings.auth.oidc = mkIf (cfg.oidcClientSecretFile != null) {
      clientSecretFile = lib.mkForce "${credentialsDir}/oidc-client-secret";
    };

    users.users.${user} = {
      isSystemUser = true;
      group = user;
      home = stateDir;
      description = "agora game server";
    };
    users.groups.${user} = {};

    environment.systemPackages = [manage restore];

    systemd.tmpfiles.rules = lib.optional cfg.backup.enable "d ${cfg.backup.directory} 0750 ${user} ${user} - -";

    systemd.services.agora = {
      description = "agora game server";
      documentation = ["https://github.com/chrisflav/agora/blob/main/docs/operations.md"];
      wantedBy = ["multi-user.target"];
      wants = ["network-online.target"];
      after = ["network-online.target"];
      restartTriggers = [configFile];
      environment.SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
      serviceConfig =
        hardening
        // {
          ExecStart = "${agora} serve --config ${configFile}";
          ExecStartPost = lib.mkIf cfg.healthCheck.enable "${healthCheck}";
          TimeoutStartSec = cfg.healthCheck.timeout + 30;
          User = user;
          Group = user;
          StateDirectory = "agora";
          StateDirectoryMode = "0750";
          WorkingDirectory = stateDir;
          Restart = "on-failure";
          RestartSec = 5;
          LoadCredential = lib.optional (cfg.oidcClientSecretFile != null) "oidc-client-secret:${cfg.oidcClientSecretFile}";
        };
    };

    systemd.services.agora-backup = mkIf cfg.backup.enable {
      description = "agora database backup";
      after = ["agora.service"];
      startAt = cfg.backup.startAt;
      serviceConfig =
        hardening
        // {
          Type = "oneshot";
          ExecStart = "${backupScript}";
          User = user;
          Group = user;
          # SQLite in WAL mode writes its shared-memory file even to read
          StateDirectory = "agora";
          ReadWritePaths = [cfg.backup.directory];
          Nice = 10;
          IOSchedulingClass = "idle";
        };
    };
    systemd.timers.agora-backup = mkIf cfg.backup.enable {
      timerConfig.Persistent = true;
    };
  };
}
