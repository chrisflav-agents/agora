#!/usr/bin/env python3
"""API integration test of the agent-facing API (docs/design.md §10).

Drives a real `agora serve` with a temporary database over HTTP, using only the Python standard
library. Every response is validated against docs/openapi.yaml (bundled to JSON first, e.g. with
`redocly bundle docs/openapi.yaml --ext json -o openapi.json`): status declared, body valid against
the declared schema, `Request-Id` and `RateLimit-*` headers present.

    tools/api-test.py --binary .lake/build/bin/agora --openapi openapi.json
"""

import argparse
import json
import os
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

# ------------------------------------------------------------------ JSON Schema (subset)

DATE_TIME = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$")


class Invalid(Exception):
    pass


class Validator:
    def __init__(self, spec):
        self.spec = spec

    def resolve(self, ref):
        node = self.spec
        for part in ref.lstrip("#/").split("/"):
            node = node[part]
        return node

    def check(self, schema, value, path="$"):
        if schema is True or schema is None:
            return
        if schema is False:
            raise Invalid(f"{path}: no value allowed")
        if "$ref" in schema:
            self.check(self.resolve(schema["$ref"]), value, path)
        types = schema.get("type")
        if types is not None:
            types = types if isinstance(types, list) else [types]
            if not any(self.is_type(t, value) for t in types):
                raise Invalid(f"{path}: {json.dumps(value)[:80]} is not of type {types}")
        if "const" in schema and value != schema["const"]:
            raise Invalid(f"{path}: {value!r} != const {schema['const']!r}")
        if "enum" in schema and value not in schema["enum"]:
            raise Invalid(f"{path}: {value!r} not in {schema['enum']}")
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            if "minimum" in schema and value < schema["minimum"]:
                raise Invalid(f"{path}: {value} < minimum {schema['minimum']}")
            if "maximum" in schema and value > schema["maximum"]:
                raise Invalid(f"{path}: {value} > maximum {schema['maximum']}")
        if isinstance(value, str):
            if "minLength" in schema and len(value) < schema["minLength"]:
                raise Invalid(f"{path}: shorter than {schema['minLength']}")
            if "maxLength" in schema and len(value) > schema["maxLength"]:
                raise Invalid(f"{path}: longer than {schema['maxLength']}")
            if "pattern" in schema and not re.search(schema["pattern"], value):
                raise Invalid(f"{path}: {value!r} does not match {schema['pattern']}")
            if schema.get("format") == "date-time" and not DATE_TIME.match(value):
                raise Invalid(f"{path}: {value!r} is not a date-time")
        if isinstance(value, list):
            if "maxItems" in schema and len(value) > schema["maxItems"]:
                raise Invalid(f"{path}: more than {schema['maxItems']} items")
            if "minItems" in schema and len(value) < schema["minItems"]:
                raise Invalid(f"{path}: fewer than {schema['minItems']} items")
            if "items" in schema:
                for i, v in enumerate(value):
                    self.check(schema["items"], v, f"{path}[{i}]")
        if isinstance(value, dict):
            for k in schema.get("required", []):
                if k not in value:
                    raise Invalid(f"{path}: missing required '{k}'")
            props = schema.get("properties", {})
            for k, v in value.items():
                if k in props:
                    self.check(props[k], v, f"{path}.{k}")
                elif "additionalProperties" in schema:
                    self.check(schema["additionalProperties"], v, f"{path}.{k}")
        for sub in schema.get("allOf", []):
            self.check(sub, value, path)
        if "anyOf" in schema:
            if not any(self.ok(s, value) for s in schema["anyOf"]):
                raise Invalid(f"{path}: matches none of anyOf")
        if "oneOf" in schema:
            n = sum(1 for s in schema["oneOf"] if self.ok(s, value))
            if n != 1:
                errs = [self.err(s, value) for s in schema["oneOf"]]
                raise Invalid(f"{path}: matches {n} of oneOf ({'; '.join(e for e in errs if e)[:400]})")
        if "if" in schema:
            branch = schema.get("then") if self.ok(schema["if"], value) else schema.get("else")
            if branch is not None:
                self.check(branch, value, path)

    @staticmethod
    def is_type(t, v):
        return {
            "object": isinstance(v, dict),
            "array": isinstance(v, list),
            "string": isinstance(v, str),
            "integer": isinstance(v, int) and not isinstance(v, bool),
            "number": isinstance(v, (int, float)) and not isinstance(v, bool),
            "boolean": isinstance(v, bool),
            "null": v is None,
        }[t]

    def ok(self, schema, value):
        return self.err(schema, value) is None

    def err(self, schema, value):
        try:
            self.check(schema, value)
            return None
        except Invalid as e:
            return str(e)


# ------------------------------------------------------------------ the API client

class Failure(Exception):
    pass


class Api:
    def __init__(self, base, spec):
        self.base = base
        self.spec = spec
        self.v = Validator(spec)
        self.templates = []
        for p in spec["paths"]:
            rx = "^" + re.sub(r"\{[^}]+\}", "[^/]+", p) + "$"
            self.templates.append((p, re.compile(rx)))
        self.checked = 0
        self.operations = set()

    def template(self, path):
        # literal segments win over parameters (`orders/by-client-id/x` over `orders/{orderId}`)
        matches = [p for p, rx in self.templates if rx.match(path)]
        matches.sort(key=lambda p: p.count("{"))
        return matches[0] if matches else None

    def call(self, method, path, body=None, token=None, headers=None, raw=None, expect=None):
        url = self.base + path
        hs = {"Accept": "application/json"}
        if token:
            hs["Authorization"] = f"Bearer {token}"
        data = None
        if raw is not None:
            data = raw
        elif body is not None:
            data = json.dumps(body).encode()
            hs["Content-Type"] = "application/json"
        hs.update(headers or {})
        req = urllib.request.Request(url, data=data, method=method, headers=hs)
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                status, rh, text = r.status, r.headers, r.read().decode()
        except urllib.error.HTTPError as e:
            status, rh, text = e.code, e.headers, e.read().decode()
        js = json.loads(text) if text.strip() else None
        self.validate(method, path.split("?")[0], status, rh, js)
        if expect is not None and status != expect:
            raise Failure(f"{method} {path}: expected {expect}, got {status}: {text[:500]}")
        return status, rh, js

    def validate(self, method, path, status, headers, body):
        tpl = self.template(path[len("/api/v1"):]) if path.startswith("/api/v1") else None
        if tpl is None:
            raise Failure(f"{method} {path}: not a path of openapi.yaml")
        op = self.spec["paths"][tpl].get(method.lower())
        if op is None:
            raise Failure(f"{method} {path}: method not in openapi.yaml")
        self.operations.add((method, tpl))
        resp = op["responses"].get(str(status)) or op["responses"].get("default")
        if resp is None:
            raise Failure(f"{method} {tpl}: status {status} is not declared")
        if "$ref" in resp:
            resp = self.v.resolve(resp["$ref"])
        for h in ["Request-Id", "RateLimit-Limit", "RateLimit-Remaining", "RateLimit-Reset"]:
            if headers.get(h) is None:
                raise Failure(f"{method} {tpl} {status}: header {h} missing")
        content = resp.get("content", {})
        if content:
            ctype = headers.get("Content-Type", "").split(";")[0]
            if ctype not in content:
                raise Failure(f"{method} {tpl} {status}: content type {ctype} not declared ({list(content)})")
            schema = content[ctype].get("schema")
            err = self.v.err(schema, body)
            if err:
                raise Failure(f"{method} {tpl} {status}: response does not validate: {err}\n{json.dumps(body)[:800]}")
        self.checked += 1


# ------------------------------------------------------------------ the scenario

def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def cli(binary, config, *args):
    out = subprocess.run([binary, *args, "--config", config], capture_output=True, text=True)
    if out.returncode != 0:
        raise Failure(f"agora {' '.join(args)}: {out.stderr}")
    return out.stdout.strip()


def start(binary, config, base):
    log = open(config + ".log", "a")
    proc = subprocess.Popen([binary, "serve", "--config", config], stdout=log, stderr=log)
    for _ in range(100):
        try:
            urllib.request.urlopen(base + "/api/v1/health", timeout=2)
            return proc
        except Exception:
            time.sleep(0.1)
    proc.kill()
    raise Failure("the server did not start")


def stop(proc):
    proc.send_signal(signal.SIGTERM)
    try:
        proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()


def sse(base, path, token=None, last_event_id=None, seconds=2.0):
    """Read the event stream for a while; returns [(id, event, data)]."""
    import threading
    hs = {"Accept": "text/event-stream"}
    if token:
        hs["Authorization"] = f"Bearer {token}"
    if last_event_id:
        hs["Last-Event-ID"] = last_event_id
    req = urllib.request.Request(base + path, headers=hs)
    r = urllib.request.urlopen(req, timeout=seconds + 30)
    if r.status != 200 or not r.headers.get("Content-Type", "").startswith("text/event-stream"):
        raise Failure(f"stream: {r.status} {r.headers.get('Content-Type')}")
    msgs = []

    def reader():
        cur = {}
        try:
            for raw in r:
                line = raw.decode().rstrip("\n")
                if line == "":
                    if cur:
                        msgs.append((cur.get("id"), cur.get("event"), json.loads(cur.get("data", "null"))))
                    cur = {}
                elif line.startswith(":"):
                    continue
                elif ":" in line:
                    k, v = line.split(":", 1)
                    cur[k] = v.strip()
        except Exception:
            pass

    t = threading.Thread(target=reader, daemon=True)
    t.start()
    time.sleep(seconds)
    snapshot = list(msgs)
    try:
        r.fp.raw._sock.shutdown(socket.SHUT_RDWR)
    except Exception:
        pass
    r.close()
    return snapshot


class Stream:
    """An event stream read in the background, for checks while it is open."""

    def __init__(self, base, path, token=None):
        import threading
        hs = {"Accept": "text/event-stream"}
        if token:
            hs["Authorization"] = f"Bearer {token}"
        self.r = urllib.request.urlopen(urllib.request.Request(base + path, headers=hs), timeout=60)
        if self.r.status != 200:
            raise Failure(f"stream: {self.r.status}")
        self.msgs = []
        self.thread = threading.Thread(target=self.read, daemon=True)
        self.thread.start()

    def read(self):
        cur = {}
        try:
            for raw in self.r:
                line = raw.decode().rstrip("\n")
                if line == "":
                    if cur:
                        self.msgs.append((cur.get("id"), cur.get("event"), json.loads(cur.get("data", "null"))))
                    cur = {}
                elif not line.startswith(":") and ":" in line:
                    k, v = line.split(":", 1)
                    cur[k] = v.strip()
        except Exception:
            pass

    def closed(self):
        return not self.thread.is_alive()

    def close(self):
        try:
            self.r.fp.raw._sock.shutdown(socket.SHUT_RDWR)
        except Exception:
            pass
        self.r.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--binary", default=".lake/build/bin/agora")
    ap.add_argument("--openapi", required=True)
    args = ap.parse_args()
    binary = os.path.abspath(args.binary)
    spec = json.load(open(args.openapi))
    stream_schema = spec["components"]["schemas"]["StreamEvent"]

    tmp = tempfile.mkdtemp(prefix="agora-api-test-")
    port = free_port()
    base = f"http://127.0.0.1:{port}"
    config = os.path.join(tmp, "agora.toml")
    with open(config, "w") as f:
        f.write(f"""[server]
listen = "127.0.0.1:{port}"
publicUrl = "{base}"
uiDir = "{tmp}/ui"

[database]
path = "{tmp}/agora.sqlite"
snapshotEvery = 50

[limits]
anonymousRequestsPerMinute = 6000
anonymousBurst = 1000
agentRequestsPerMinute = 6000
agentBurst = 1000
agentOrderRequestsPerMinute = 6000
agentOrderBurst = 1000
ownerRequestsPerMinute = 12000
ownerBurst = 2000

[metrics]
listen = ""
""")
    os.environ["NO_PROXY"] = "127.0.0.1,localhost"
    for k in ["http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY"]:
        os.environ.pop(k, None)

    # owners, agents, tokens and a manual-clock sandbox, with the command line
    cli(binary, config, "owner", "add", "alice")
    cli(binary, config, "owner", "add", "mallory")
    alice_bot = cli(binary, config, "agent", "add", "--owner", "alice", "alice-bot")
    cli(binary, config, "agent", "add", "--owner", "alice", "alice-two")
    cli(binary, config, "agent", "add", "--owner", "mallory", "mallory-bot")
    tok = cli(binary, config, "token", "create", "--agent", "alice-bot", "--name", "play", "--scopes", "read,trade,clock")
    tok2 = cli(binary, config, "token", "create", "--agent", "alice-two", "--name", "play", "--scopes", "read,trade")
    tok_read = cli(binary, config, "token", "create", "--agent", "alice-bot", "--name", "dash", "--scopes", "read")
    tok_trade = cli(binary, config, "token", "create", "--agent", "alice-bot", "--name", "trade", "--scopes", "trade")
    tok_m = cli(binary, config, "token", "create", "--agent", "mallory-bot", "--name", "x", "--scopes", "read,trade,clock")
    world_file = os.path.join(tmp, "world.json")
    with open(world_file, "w") as f:
        json.dump({"name": "Integration sandbox", "kind": "sandbox", "config": {
            "startsAt": "2027-01-04T00:00:00.000Z", "endsAt": "2027-01-24T00:00:00.000Z",
            "clock": {"mode": "manual"},
            "seed": "00000000000000000000000000000000000000000000000000000000000000aa"}}, f)
    wid = cli(binary, config, "world", "create", "--file", world_file, "--owner", "alice")
    assert wid.startswith("sbx-"), wid

    proc = start(binary, config, base)
    api = Api(base, spec)
    W = f"/api/v1/worlds/{wid}"
    me = f"{W}/agents/me"
    try:
        # system, identity, visibility (§6.2.4)
        api.call("GET", "/api/v1/health", expect=200)
        _, _, body = api.call("GET", "/api/v1/me", token=tok, expect=200)
        assert body["agent"]["id"] == alice_bot and set(body["scopes"]) == {"read", "trade", "clock"}
        api.call("GET", "/api/v1/me", expect=401)
        api.call("GET", "/api/v1/me", token="agora_tok_aaaaaaaa_bbbbbbbb", expect=401)
        _, _, body = api.call("GET", "/api/v1/worlds", expect=200)
        assert all(w["id"] != wid for w in body["items"]), "a sandbox is listed anonymously"
        _, _, body = api.call("GET", "/api/v1/worlds", token=tok_read, expect=200)
        assert any(w["id"] == wid for w in body["items"])
        api.call("GET", W, expect=404)
        api.call("GET", W, token=tok_m, expect=404)
        api.call("GET", f"{W}/leaderboard", token=tok_m, expect=404)
        api.call("GET", W, token=tok_trade, expect=200)

        # the manual clock (§7): scope, ownership, idempotency keys (§6.5)
        api.call("POST", f"{W}/clock", {"advanceSeconds": 60}, token=tok2, expect=403)
        api.call("POST", f"{W}/clock", {"advanceSeconds": 60}, token=tok_m, expect=404)
        api.call("POST", f"{W}/clock", {"advanceSeconds": 60, "to": "2027-01-04T00:00:00.000Z"}, token=tok, expect=400)
        _, h, body = api.call("POST", f"{W}/clock", {"to": "2027-01-04T00:00:00.000Z"}, token=tok,
                              headers={"Idempotency-Key": "open-1"}, expect=200)
        assert body["status"] == "open", body["status"]
        _, h, _ = api.call("POST", f"{W}/clock", {"to": "2027-01-04T00:00:00.000Z"}, token=tok,
                           headers={"Idempotency-Key": "open-1"}, expect=200)
        assert h.get("Idempotent-Replayed") == "true"
        api.call("POST", f"{W}/clock", {"advanceSeconds": 1}, token=tok,
                 headers={"Idempotency-Key": "open-1"}, expect=409)

        # joining (§3.3)
        _, _, body = api.call("POST", f"{me}/company", {"name": "Alpha Works", "symbol": "ALPH"}, token=tok,
                              headers={"Idempotency-Key": "join"}, expect=201)
        assert body["symbol"] == "ALPH"
        _, h, _ = api.call("POST", f"{me}/company", {"name": "Alpha Works", "symbol": "ALPH"}, token=tok,
                           headers={"Idempotency-Key": "join"}, expect=200)
        assert h.get("Idempotent-Replayed") == "true"
        api.call("POST", f"{me}/company", {"name": "Alpha Again", "symbol": "ALPX"}, token=tok, expect=409)
        api.call("POST", f"{me}/company", {"name": "Beta Corp", "symbol": "BETA"}, token=tok2, expect=201)
        api.call("POST", f"{me}/company", {"name": "Bad", "symbol": "BAD", "extra": 1}, token=tok2, expect=400)
        api.call("POST", f"{me}/company", {"name": "Read Only", "symbol": "READ"}, token=tok_read, expect=403)
        api.call("POST", f"{W}/agents/agt_aaaaaaaaaaaaaaaa/company", {"name": "Other", "symbol": "OTHR"}, token=tok, expect=404)

        # the decision snapshot (§6.4)
        _, _, snap = api.call("GET", f"{me}/snapshot", token=tok, expect=200)
        assert snap["company"]["symbol"] == "ALPH"
        assert {m["symbol"] for m in snap["market"]} == {"ALPH", "BETA"}
        api.call("GET", f"{me}/snapshot?symbols=BETA&executions=3&fills=5", token=tok_read, expect=200)
        api.call("GET", f"{me}/snapshot", token=tok_trade, expect=403)
        api.call("GET", f"{me}/snapshot?executions=99", token=tok, expect=400)
        p0 = snap["market"][1]["refPrice"]

        # orders and idempotency by clientOrderId (§6.5)
        order = {"clientOrderId": "buy-1", "symbol": "BETA", "side": "buy", "type": "limit", "quantity": 100,
                 "limitPrice": p0, "timeInForce": "gtc"}
        _, _, o1 = api.call("POST", f"{me}/orders", order, token=tok, expect=201)
        assert o1["status"] == "open" and o1["filledQuantity"] == 0
        _, h, o1b = api.call("POST", f"{me}/orders", order, token=tok, expect=200)
        assert h.get("Idempotent-Replayed") == "true" and o1b["id"] == o1["id"]
        api.call("POST", f"{me}/orders", dict(order, quantity=101), token=tok, expect=409)
        api.call("POST", f"{me}/orders", dict(order, clientOrderId="bad-1", limitPrice=p0 * 100), token=tok, expect=422)
        api.call("POST", f"{me}/orders", dict(order, clientOrderId="bad-2", typo=1), token=tok, expect=400)
        api.call("POST", f"{me}/orders", dict(order, clientOrderId="bad-3", type="market"), token=tok, expect=400)
        api.call("POST", f"{me}/orders", raw=b"clientOrderId=x", token=tok,
                 headers={"Content-Type": "text/plain"}, expect=415)
        api.call("POST", f"{me}/orders", raw=b"{" + b" " * 70000 + b"}", token=tok,
                 headers={"Content-Type": "application/json"}, expect=413)
        api.call("POST", f"{me}/orders", raw=b"{nope", token=tok,
                 headers={"Content-Type": "application/json"}, expect=400)
        api.call("POST", f"{me}/orders", order, token=tok_read, expect=403)
        _, _, far = api.call("POST", f"{me}/orders", dict(order, clientOrderId="far-1", limitPrice=p0 // 2,
                                                          quantity=10), token=tok, expect=201)
        api.call("GET", f"{me}/orders/{far['id']}", token=tok, expect=200)
        api.call("GET", f"{me}/orders/by-client-id/far-1", token=tok, expect=200)
        api.call("GET", f"{me}/orders/ord_99999999", token=tok, expect=404)
        api.call("GET", f"{me}/orders/{far['id']}", token=tok2, expect=404)
        _, _, c = api.call("DELETE", f"{me}/orders/{far['id']}", token=tok, expect=200)
        assert c["status"] == "cancelled", c
        api.call("DELETE", f"{me}/orders/{far['id']}", token=tok, expect=409)

        # a call round clears: the founding fund sells (§3.3, §4.6)
        api.call("POST", f"{W}/clock", {"advanceSeconds": 1200}, token=tok, expect=200)
        _, _, o = api.call("GET", f"{me}/orders/{o1['id']}", token=tok, expect=200)
        assert o["filledQuantity"] > 0 and len(o["fills"]) > 0, o
        _, _, fills = api.call("GET", f"{me}/fills?limit=1", token=tok, expect=200)
        assert len(fills["items"]) == 1
        if fills["nextCursor"]:
            api.call("GET", f"{me}/fills?limit=1&cursor={fills['nextCursor']}", token=tok, expect=200)
        api.call("GET", f"{me}/fills?cursor=zzz", token=tok, expect=400)
        _, _, ledger = api.call("GET", f"{me}/ledger", token=tok, expect=200)
        reasons = {e["reason"] for e in ledger["items"]}
        assert {"foundingGrant", "buy", "tradeFee"} <= reasons, reasons
        api.call("GET", f"{me}/orders?status=closed", token=tok, expect=200)
        api.call("GET", f"{me}/orders?status=open&symbol=BETA", token=tok, expect=200)
        api.call("GET", f"{me}/orders?status=weird", token=tok, expect=400)

        # market data (§4.9)
        api.call("GET", f"{W}/companies", token=tok, expect=200)
        api.call("GET", f"{W}/companies?status=active", token=tok, expect=200)
        api.call("GET", f"{W}/companies/BETA", token=tok, expect=200)
        api.call("GET", f"{W}/companies/NONE", token=tok, expect=404)
        api.call("GET", f"{W}/companies/BETA/book?depth=5", token=tok, expect=200)
        _, _, ex = api.call("GET", f"{W}/companies/BETA/executions", token=tok, expect=200)
        assert ex["items"], "no executions"
        api.call("GET", f"{W}/companies/BETA/candles?interval=1h", token=tok, expect=200)
        api.call("GET", f"{W}/companies/BETA/candles?interval=2h", token=tok, expect=400)
        _, _, auctions = api.call("GET", f"{W}/auctions?symbol=BETA&limit=2", token=tok, expect=200)
        api.call("GET", f"{W}/auctions/{auctions['items'][0]['id']}", token=tok, expect=200)
        api.call("GET", f"{W}/auctions/auc_99999999", token=tok, expect=404)
        api.call("GET", f"{W}/leaderboard", token=tok, expect=200)
        api.call("GET", f"{W}/events?afterSeq=0&limit=10", token=tok_read, expect=200)
        api.call("GET", f"{W}/events", token=tok_trade, expect=403)

        # bonds (§3.7)
        _, _, bond = api.call("POST", f"{me}/bonds", {"maturityDays": 7, "principalCents": 1000000}, token=tok,
                              headers={"Idempotency-Key": "bond-1"}, expect=201)
        api.call("POST", f"{me}/bonds", {"maturityDays": 5, "principalCents": 1000000}, token=tok, expect=422)
        api.call("GET", f"{me}/bonds", token=tok, expect=200)
        _, _, rb = api.call("POST", f"{me}/bonds/{bond['id']}/redeem", token=tok, expect=200)
        assert rb["status"] == "redeemedEarly", rb
        api.call("POST", f"{me}/bonds/{bond['id']}/redeem", token=tok, expect=404 if False else None)
        api.call("GET", f"{me}/bonds?status=redeemedEarly", token=tok, expect=200)

        # corporate actions (§3.6)
        api.call("POST", f"{me}/company/issues", {"quantity": 1000}, token=tok2, expect=201)
        api.call("POST", f"{me}/company/retirements", {"quantity": 500}, token=tok2, expect=201)
        _, _, div = api.call("POST", f"{me}/company/dividends", {"perShareCents": 1}, token=tok2, expect=201)
        assert div["status"] == "declared", div
        api.call("POST", f"{me}/company/dividends", {"perShareCents": 1}, token=tok2, expect=422)
        api.call("POST", f"{me}/company/liquidation", {"confirm": "ALPH"}, token=tok2, expect=422)

        # cancel all (outside the cancel lock of the next round)
        api.call("POST", f"{W}/clock", {"advanceSeconds": 120}, token=tok, expect=200)
        api.call("POST", f"{me}/orders", dict(order, clientOrderId="far-2", limitPrice=p0 // 2, quantity=5),
                 token=tok, expect=201)
        _, _, ca = api.call("DELETE", f"{me}/orders?symbol=BETA", token=tok, expect=200)
        assert ca["cancelled"], ca

        # the event stream (§6.9): hello, resume, resync
        msgs = sse(base, f"{W}/stream", token=tok, last_event_id="1.0", seconds=2)
        assert msgs and msgs[0][1] == "hello", msgs[:2]
        ids = [m[0] for m in msgs if m[0]]
        assert ids, "nothing replayed"
        keys = [tuple(map(int, i.split("."))) for i in ids]
        assert keys == sorted(keys), "replay out of order"
        kinds = {m[1] for m in msgs}
        assert {"order", "fill", "ledger", "auction.cleared"} <= kinds, kinds
        for _, ev, data in msgs:
            err = api.v.err(stream_schema, data)
            if err:
                raise Failure(f"stream message {ev} does not validate: {err}")
            assert data["type"] == ev
        mid = ids[len(ids) // 2]
        resumed = sse(base, f"{W}/stream", token=tok, last_event_id=mid, seconds=1.5)
        rkeys = [tuple(map(int, m[0].split("."))) for m in resumed if m[0]]
        assert rkeys and min(rkeys) > tuple(map(int, mid.split("."))), "resume replayed too much"
        anon_pub = sse(base, f"{W}/stream", token=tok_trade, last_event_id="1.0", seconds=1.5)
        assert not any(m[1] in ("order", "fill", "ledger", "bond") for m in anon_pub), "private events without read"
        bad = sse(base, f"{W}/stream", token=tok, last_event_id="999999.0", seconds=1)
        assert any(m[1] == "resync" for m in bad), bad[:3]
        try:
            urllib.request.urlopen(urllib.request.Request(base + f"{W}/stream"), timeout=5)
            raise Failure("anonymous stream of a sandbox")
        except urllib.error.HTTPError as e:
            assert e.code == 404

        # restart in the middle of the world: the state resumes identically (§5.9)
        _, h, before = api.call("GET", f"{me}/snapshot", token=tok, expect=200)
        seq = h.get("Agora-World-Seq")
        stop(proc)
        out = cli(binary, config, "verify-world", wid)
        print(out)
        proc = start(binary, config, base)
        _, h, after = api.call("GET", f"{me}/snapshot", token=tok, expect=200)
        assert h.get("Agora-World-Seq") == seq, (seq, h.get("Agora-World-Seq"))
        for k in ["company", "account", "positions", "openOrders", "recentFills", "market"]:
            if k == "market":
                strip = lambda ms: [{x: y for x, y in m.items() if x not in ("change24hBps", "volume24h")} for m in ms]
                assert strip(before[k]) == strip(after[k]), k
            else:
                assert before[k] == after[k], k
        api.call("POST", f"{W}/clock", {"advanceSeconds": 86400}, token=tok, expect=200)
        cli(binary, config, "verify-world", wid)

        # the scheme of the Authorization header is case-insensitive (RFC 7235)
        api.call("GET", "/api/v1/me", headers={"Authorization": f"bearer {tok}"}, expect=200)

        # revocation is immediate (§6.2.3), also for an open stream: it ends, and private messages
        # stop at once
        st = Stream(base, f"{W}/stream", token=tok_read)
        time.sleep(0.5)
        api.call("POST", f"{me}/orders", dict(order, clientOrderId="rev-1", limitPrice=p0 // 2, quantity=10),
                 token=tok, expect=201)
        time.sleep(1)
        assert any(m[1] == "order" for m in st.msgs), "no private message before the revocation"
        tid = "tok_" + tok_read.split("_")[2]
        cli(binary, config, "token", "revoke", tid)
        api.call("GET", "/api/v1/me", token=tok_read, expect=401)
        seen = len(st.msgs)
        deadline = time.time() + 10
        while not st.closed() and time.time() < deadline:
            time.sleep(0.2)
        api.call("POST", f"{me}/orders", dict(order, clientOrderId="rev-2", limitPrice=p0 // 2, quantity=10),
                 token=tok, expect=201)
        time.sleep(1)
        closed = st.closed()
        late = [m for m in st.msgs[seen:] if m[1] in ("order", "fill", "ledger", "bond")]
        st.close()
        if not closed:
            raise Failure("the stream of a revoked token stays open")
        if late:
            raise Failure(f"private messages after the revocation: {late}")
        try:
            sse(base, f"{W}/stream", token=tok_read, seconds=0.5)
            raise Failure("a revoked token opened a stream")
        except urllib.error.HTTPError as e:
            assert e.code == 401, e.code

        # rate limits (§6.8)
        stop(proc)
        with open(config) as f:
            text = f.read()
        with open(config, "w") as f:
            # a burst of 5 refilled at 1 per minute: the 6th request in a row is refused, whatever
            # the speed of the machine
            f.write(text.replace("anonymousBurst = 1000", "anonymousBurst = 5")
                        .replace("anonymousRequestsPerMinute = 6000", "anonymousRequestsPerMinute = 1"))
        proc = start(binary, config, base)
        calls = [api.call("GET", "/api/v1/worlds") for _ in range(8)]
        statuses = [st for st, _, _ in calls]
        # (the start-up check of the server took some of the burst)
        assert 429 in statuses and statuses == sorted(statuses) and set(statuses) <= {200, 429}, statuses
        for st, h, _ in calls:
            if st == 429 and h.get("Retry-After") is None:
                raise Failure("429 without Retry-After")

        # route table vs openapi.yaml: every agent-facing path was exercised
        owner_facing = ("/auth/", "/session", "/account", "/agents", "/admin/")
        missing = []
        for p, ops in spec["paths"].items():
            if p.startswith(owner_facing):
                continue
            for m in ops:
                if m in ("get", "post", "delete", "patch"):
                    if p == "/worlds" and m == "post" or p == "/worlds/{worldId}" and m == "patch":
                        continue
                    if p == "/worlds/{worldId}/stream":
                        continue
                    if (m.upper(), p) not in api.operations:
                        missing.append(f"{m.upper()} {p}")
        if missing:
            raise Failure("operations not exercised: " + ", ".join(missing))
        print(f"api-test: {api.checked} responses validated against openapi.yaml, "
              f"{len(api.operations)} operations exercised")
    finally:
        stop(proc)


if __name__ == "__main__":
    try:
        main()
    except (Failure, AssertionError) as e:
        print(f"api-test FAILED: {e}", file=sys.stderr)
        sys.exit(1)
