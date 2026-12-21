# The NixOS VM test of the deployment (docs/design.md §11, row 7): a fresh machine with
# `services.agora` serves the UI and the API, passes /api/v1/health, survives a restart, backs up on
# its timer's service with retention, and comes back from a backup with `agora-restore`.
{self}: {pkgs, ...}: let
  world = id:
    pkgs.writeText "${id}.json" (builtins.toJSON {
      inherit id;
      name = "World ${id}";
      kind = "public";
      config = {
        startsAt = "2030-01-07T00:00:00.000Z";
        endsAt = "2030-02-07T00:00:00.000Z";
      };
    });
in {
  name = "agora";

  nodes.machine = {
    imports = [self.nixosModules.agora];
    services.agora = {
      enable = true;
      settings = {
        server.publicUrl = "http://machine";
        auth.registration = "closed";
      };
      backup = {
        keepHourly = 2;
        keepDaily = 2;
      };
    };
    environment.systemPackages = [pkgs.curl pkgs.jq pkgs.sqlite];
    virtualisation.memorySize = 2048;
  };

  testScript = ''
    api = "http://127.0.0.1:8080"

    def worlds():
        return machine.succeed(f"curl -fsS {api}/api/v1/worlds | jq -c '[.items[].id] | sort'").strip()

    def healthy():
        machine.wait_for_unit("agora.service")
        machine.wait_until_succeeds(f"curl -fsS {api}/api/v1/health | jq -e '.status == \"ok\" and .database == \"ok\"'")

    machine.start()
    healthy()

    with subtest("the UI is served with its configuration"):
        index = machine.succeed(f"curl -fsS {api}/")
        assert 'name="agora-config"' in index, index
        assert "__AGORA_CONFIG__" not in index, "the configuration placeholder was not filled in"
        asset = machine.succeed(f"curl -fsS {api}/ | grep -o '/assets/[^\"]*\\.js' | head -n1").strip()
        assert asset, "index.html names no script"
        machine.succeed(f"curl -fsS -D - -o /dev/null {api}{asset} | grep -i 'cache-control: public, max-age=31536000, immutable'")
        # a client-side route gets index.html
        machine.succeed(f"curl -fsS {api}/worlds/anything | grep -q agora-config")

    with subtest("the API answers"):
        assert worlds() == "[]", worlds()
        machine.succeed(f"curl -fsS {api}/api/v1/health | jq -e '.version == \"${self.packages.${pkgs.stdenv.hostPlatform.system}.agora-server.version}\"'")
        machine.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' {api}/api/v1/me | grep -qx 401")
        machine.succeed("curl -fsS http://127.0.0.1:9464/metrics | grep -q '^agora_http_requests_total'")

    with subtest("the service is hardened"):
        machine.succeed("systemctl show agora.service -p User | grep -qx User=agora")
        print(machine.succeed("systemd-analyze security agora.service --no-pager | tail -n1"))
        machine.succeed("systemctl show agora.service -p ProtectSystem | grep -qx ProtectSystem=strict")
        machine.succeed("systemctl show agora.service -p NoNewPrivileges | grep -qx NoNewPrivileges=yes")

    with subtest("worlds created on the command line are served"):
        machine.succeed("agora-manage world create --file ${world "before"}")
        machine.wait_until_succeeds(f"curl -fsS {api}/api/v1/worlds | jq -e '[.items[].id] == [\"before\"]'")

    with subtest("the backup timer's service writes a backup and keeps the retention"):
        machine.succeed("systemctl list-timers agora-backup.timer | grep -q agora-backup")
        # older backups: two of 2026-12-01, one of 2026-12-02
        for stamp in ["20261201T010000Z", "20261201T020000Z", "20261202T010000Z"]:
            machine.succeed(f"install -o agora -g agora -m 0640 /dev/null /var/backup/agora/agora-{stamp}.sqlite")
        # the partial copy of an interrupted run
        machine.succeed("install -o agora -g agora -m 0640 /dev/null /var/backup/agora/.agora-20261130T010000Z.sqlite.partial")
        machine.succeed("systemctl start agora-backup.service")
        machine.fail("ls -A /var/backup/agora | grep -q partial")
        files = machine.succeed("ls /var/backup/agora").split()
        new = [f for f in files if f.startswith("agora-") and f not in
               ["agora-20261201T010000Z.sqlite", "agora-20261201T020000Z.sqlite", "agora-20261202T010000Z.sqlite"]]
        assert len(new) == 1, files
        backup = "/var/backup/agora/" + new[0]
        # kept: the 2 newest (today's, 12-02) and the newest of each of the 2 latest days (today, 12-02)
        assert sorted(files) == sorted([new[0], "agora-20261202T010000Z.sqlite"]), files
        machine.succeed(f"sqlite3 {backup} 'PRAGMA integrity_check' | grep -qx ok")

    with subtest("a world created after the backup"):
        machine.succeed("agora-manage world create --file ${world "after"}")
        machine.wait_until_succeeds(f"curl -fsS {api}/api/v1/worlds | jq -e '[.items[].id] | sort == [\"after\", \"before\"]'")

    with subtest("the service survives a restart"):
        machine.systemctl("restart agora.service")
        healthy()
        assert worlds() == '["after","before"]', worlds()

    with subtest("the service comes back from the backup"):
        machine.succeed(f"agora-restore {backup}")
        healthy()
        # the replaced database is kept, and the backups are scheduled again
        machine.succeed("ls /var/lib/agora/agora.sqlite.before-restore-*")
        machine.succeed("systemctl is-active agora-backup.timer")
        assert worlds() == '["before"]', worlds()
        machine.succeed("agora-manage verify-world before")
        index = machine.succeed(f"curl -fsS {api}/")
        assert 'name="agora-config"' in index

    with subtest("the service survives a reboot"):
        machine.shutdown()
        machine.start()
        healthy()
        assert worlds() == '["before"]', worlds()
  '';
}
