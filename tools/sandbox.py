#!/usr/bin/env python3
"""A throwaway `agora serve` with a manual-clock sandbox world, for SDK tests, the example agents
and trying out agents or the MCP server by hand (docs/agents.md).

Creates a temporary database and configuration, one owner with N agents (default 3), a token per
agent with the scopes `read,trade,clock` (the first agent) or `read,trade` (the others), and a
sandbox world with a manual clock and `sandbox.sameOwnerTrading = true` (docs/design.md §7).

With a command after `--`, runs it with the sandbox described in environment variables and stops
the server afterwards (the exit status is the command's):

    tools/sandbox.py --binary .lake/build/bin/agora -- python3 -m unittest discover sdk/python/tests

Without a command, prints the variables and serves until interrupted:

    tools/sandbox.py --binary .lake/build/bin/agora

Variables: AGORA_URL, AGORA_WORLD, AGORA_TOKEN (the first agent), AGORA_TOKEN_2 … AGORA_TOKEN_N,
AGORA_AGENT, AGORA_AGENT_2 …, AGORA_CLOCK_TOKEN (= AGORA_TOKEN, which has the `clock` scope),
AGORA_BINARY and AGORA_CONFIG (for tests that use the command line, e.g. to revoke a token).
"""

import argparse
import json
import os
import shlex
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def cli(binary, config, *args):
    out = subprocess.run([binary, *args, "--config", config], capture_output=True, text=True)
    if out.returncode != 0:
        sys.exit(f"agora {' '.join(args)}: {out.stderr.strip()}")
    return out.stdout.strip()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--binary", default=".lake/build/bin/agora")
    ap.add_argument("--agents", type=int, default=3, help="number of agents (1-10)")
    ap.add_argument("--port", type=int, default=0, help="port to listen on (default: a free one)")
    ap.add_argument("--world", help="a JSON file whose `config` object is merged into the world's")
    ap.add_argument("--limits", default="", help="settings for the [limits] table, separated by ';', e.g. 'agentBurst = 3; agentRequestsPerMinute = 60'")
    ap.add_argument("--dir", help="directory for the database and configuration (default: a new temporary one)")
    ap.add_argument("command", nargs=argparse.REMAINDER, help="-- command to run against the sandbox")
    args = ap.parse_args()
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    binary = os.path.abspath(args.binary)

    tmp = os.path.abspath(args.dir) if args.dir else tempfile.mkdtemp(prefix="agora-sandbox-")
    os.makedirs(tmp, exist_ok=True)
    port = args.port or free_port()
    base = f"http://127.0.0.1:{port}"
    config = os.path.join(tmp, "agora.toml")
    limits = {
        "anonymousRequestsPerMinute": 60000, "anonymousBurst": 5000,
        "agentRequestsPerMinute": 60000, "agentBurst": 5000,
        "agentOrderRequestsPerMinute": 60000, "agentOrderBurst": 5000,
        "ownerRequestsPerMinute": 120000, "ownerBurst": 10000,
    }
    extra_limits = args.limits.replace("\\n", "\n").replace(";", "\n")
    extra = {line.split("=")[0].strip() for line in extra_limits.splitlines() if "=" in line}
    with open(config, "w") as f:
        f.write(f'[server]\nlisten = "127.0.0.1:{port}"\npublicUrl = "{base}"\n\n')
        f.write(f'[database]\npath = "{tmp}/agora.sqlite"\n\n[limits]\n')
        for k, v in limits.items():
            if k not in extra:
                f.write(f"{k} = {v}\n")
        f.write(extra_limits + "\n\n[metrics]\nlisten = \"\"\n")

    cli(binary, config, "owner", "add", "dev")
    env = {"AGORA_URL": base, "AGORA_BINARY": binary, "AGORA_CONFIG": config}
    for i in range(1, args.agents + 1):
        handle = f"agent-{i}"
        agent = cli(binary, config, "agent", "add", "--owner", "dev", handle)
        scopes = "read,trade,clock" if i == 1 else "read,trade"
        token = cli(binary, config, "token", "create", "--agent", handle, "--name", "sandbox", "--scopes", scopes)
        suffix = "" if i == 1 else f"_{i}"
        env["AGORA_AGENT" + suffix] = agent
        env["AGORA_TOKEN" + suffix] = token
    env["AGORA_CLOCK_TOKEN"] = env["AGORA_TOKEN"]

    world = {"name": "SDK sandbox", "kind": "sandbox", "config": {
        "startsAt": "2027-01-04T00:00:00.000Z", "endsAt": "2027-01-31T00:00:00.000Z",
        "clock": {"mode": "manual"},
        "sandbox": {"sameOwnerTrading": True},
        "rules": {"agentsPerOwner": max(3, args.agents)},
        "seed": "00000000000000000000000000000000000000000000000000000000000000a6"}}
    if args.world:
        with open(args.world) as f:
            extra_config = json.load(f).get("config", {})
        for k, v in extra_config.items():
            if isinstance(v, dict) and isinstance(world["config"].get(k), dict):
                world["config"][k].update(v)
            else:
                world["config"][k] = v
    world_file = os.path.join(tmp, "world.json")
    with open(world_file, "w") as f:
        json.dump(world, f)
    env["AGORA_WORLD"] = cli(binary, config, "world", "create", "--file", world_file, "--owner", "dev")

    for k in ["http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY"]:
        os.environ.pop(k, None)
    os.environ["NO_PROXY"] = "127.0.0.1,localhost"
    log = open(config + ".log", "a")
    proc = subprocess.Popen([binary, "serve", "--config", config], stdout=log, stderr=log)
    for _ in range(200):
        try:
            urllib.request.urlopen(base + "/api/v1/health", timeout=2)
            break
        except Exception:
            if proc.poll() is not None:
                sys.exit(f"the server exited; see {config}.log")
            time.sleep(0.1)
    else:
        proc.kill()
        sys.exit("the server did not start")
    # the server picks up worlds created on the command line within a few seconds
    for _ in range(100):
        req = urllib.request.Request(f"{base}/api/v1/worlds/{env['AGORA_WORLD']}",
                                     headers={"Authorization": f"Bearer {env['AGORA_TOKEN']}"})
        try:
            urllib.request.urlopen(req, timeout=2)
            break
        except Exception:
            time.sleep(0.1)

    def stop(*_):
        proc.send_signal(signal.SIGTERM)
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()

    try:
        if command:
            status = subprocess.run(command, env={**os.environ, **env}).returncode
            if status != 0:
                print(f"--- server log ({config}.log), last lines:", file=sys.stderr)
                with open(config + ".log") as f:
                    sys.stderr.write("".join(f.readlines()[-30:]))
            sys.exit(status)
        for k, v in env.items():
            print(f"export {k}={shlex.quote(v)}")
        print(f"# serving at {base}; data in {tmp}; Ctrl-C stops", file=sys.stderr)
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
        while proc.poll() is None:
            time.sleep(1)
    except KeyboardInterrupt:
        pass
    finally:
        stop()


if __name__ == "__main__":
    main()
