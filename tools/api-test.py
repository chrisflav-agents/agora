#!/usr/bin/env python3
"""API integration test (docs/design.md §10).

Drives a real `agora serve` with a temporary database over HTTP, using only the Python standard
library. Every response is validated against docs/openapi.yaml (bundled to JSON first, e.g. with
`redocly bundle docs/openapi.yaml --ext json -o openapi.json`): status declared, body valid against
the declared schema, `Request-Id` and `RateLimit-*` headers present. Every operation of the
document is exercised: the agent-facing API with tokens, the owner-facing API with browser sessions
(CSRF, same-origin CORS, cross-owner isolation) and the OIDC login against a fake provider that
this script runs (discovery, JWKS, authorization with PKCE, token endpoint, RS256 ID tokens signed
with a key generated here).

    tools/api-test.py --binary .lake/build/bin/agora --openapi openapi.json
"""

import argparse
import base64
import hashlib
import http.client
import http.server
import html
import json
import random
import threading
import urllib.parse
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

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


OPENER = urllib.request.build_opener(NoRedirect)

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
            with OPENER.open(req, timeout=30) as r:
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


def raw_get(base, path, method="GET"):
    """A request with the path sent exactly as given (no normalisation): status, headers, body."""
    u = urllib.parse.urlsplit(base)
    conn = http.client.HTTPConnection(u.hostname, u.port, timeout=30)
    try:
        conn.request(method, path)
        r = conn.getresponse()
        return r.status, r.headers, r.read()
    finally:
        conn.close()


UI_INDEX = '<!doctype html><html><head><meta name="agora-config" content="__AGORA_CONFIG__" />' \
    '<script type="module" src="/assets/app-abc123.js"></script></head><body></body></html>'
UI_CSP = ("default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; "
          "font-src 'self'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'")


def check_ui(base):
    """The built UI (§8.1, §9.1, §6.11): files, SPA fallback, client configuration, path safety."""
    config = {"oidc": {"displayName": "pyle"}, "ownerTrading": False, "registration": "approval"}
    index = UI_INDEX.replace("__AGORA_CONFIG__", html.escape(json.dumps(config, separators=(",", ":")), quote=True)
                             .replace("&#x27;", "&#39;"))
    for path in ["/", "/index.html", "/w/some-world/c/ABC", "/login?error=x"]:
        st, h, body = raw_get(base, path)
        assert st == 200, (path, st, body[:200])
        assert h.get("Content-Type") == "text/html; charset=utf-8", (path, h.get("Content-Type"))
        assert body.decode() == index, (path, body[:300])
        assert h.get("Cache-Control") == "no-cache", (path, h.get("Cache-Control"))
        assert h.get("Content-Security-Policy") == UI_CSP, (path, h.get("Content-Security-Policy"))
        for k, v in [("X-Content-Type-Options", "nosniff"), ("Referrer-Policy", "same-origin"),
                     ("X-Frame-Options", "DENY")]:
            assert h.get(k) == v, (path, k, h.get(k))
    st, h, body = raw_get(base, "/assets/app-abc123.js")
    assert st == 200 and body == b"console.log('agora')\n", (st, body)
    assert h.get("Content-Type") == "text/javascript; charset=utf-8", h.get("Content-Type")
    assert h.get("Cache-Control") == "public, max-age=31536000, immutable", h.get("Cache-Control")
    assert h.get("Content-Security-Policy") == UI_CSP
    # HEAD: the same headers, no body
    st, h, body = raw_get(base, "/assets/app-abc123.js", "HEAD")
    assert st == 200 and body == b"" and h.get("Cache-Control") == "public, max-age=31536000, immutable", (st, body)
    assert h.get("Content-Length") == str(len("console.log('agora')\n")), h.get("Content-Length")
    # a missing hashed asset is a 404, not HTML
    st, h, body = raw_get(base, "/assets/app-old.js")
    assert st == 404 and h.get("Content-Type") == "application/problem+json", st
    assert json.loads(body)["requestId"] == h.get("Request-Id") != "req_0", (body, h.get("Request-Id"))
    # nothing outside uiDir, however the path is spelled
    for path in ["/%2e%2e/%2e%2e/etc/passwd", "/../../etc/passwd", "/assets/..%2f..%2fagora.toml",
                 "/..%2fagora.toml", "/%2e%2e%2fagora.toml", "/.%2e/agora.toml", "/assets/%2e%2e/%2e%2e/agora.toml",
                 "/ui/..%5c..%5cagora.toml", "/oidc-secret", "/%2e%2e/oidc-secret", "/index.html%00.js"]:
        st, h, body = raw_get(base, path)
        assert st in (200, 400, 404), (path, st)
        assert b"[server]" not in body and b"client-secret-for-tests" not in body and b"root:" not in body, (path, body[:200])
        if st == 200:
            assert body.decode() == index, (path, body[:200])
    # other methods on UI paths, and unknown API paths: 404 problems
    for method, path in [("POST", "/"), ("DELETE", "/index.html"), ("GET", "/api/v2/x"), ("GET", "/api"),
                         ("GET", "/api/v1/nope"), ("HEAD", "/api/v2/x")]:
        st, h, body = raw_get(base, path, method)
        assert st == 404, (method, path, st)
        assert h.get("Content-Type") == "application/problem+json", (method, path, h.get("Content-Type"))
        if method != "HEAD":
            problem = json.loads(body)
            assert problem["code"] == "not_found", (method, path, body)
            # a real request id, the same as in the header
            assert problem["requestId"] == h.get("Request-Id") != "req_0", (method, path, problem, h.get("Request-Id"))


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


# ------------------------------------------------------------------ a fake OpenID Connect provider

def b64url(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def is_probable_prime(n, rounds=24):
    if n < 4:
        return n in (2, 3)
    for p in (2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37):
        if n % p == 0:
            return n == p
    d, r = n - 1, 0
    while d % 2 == 0:
        d //= 2
        r += 1
    for _ in range(rounds):
        x = pow(random.randrange(2, n - 2), d, n)
        if x in (1, n - 1):
            continue
        for _ in range(r - 1):
            x = pow(x, 2, n)
            if x == n - 1:
                break
        else:
            return False
    return True


def rsa_keypair(bits=2048):
    """An RSA key (e = 65537) generated with the standard library only (test use)."""
    e = 65537
    while True:
        ps = []
        while len(ps) < 2:
            c = random.getrandbits(bits // 2) | (1 << (bits // 2 - 1)) | (1 << (bits // 2 - 2)) | 1
            if is_probable_prime(c) and (c - 1) % e != 0:
                ps.append(c)
        p, q = ps
        n = p * q
        if n.bit_length() == bits and p != q:
            return n, e, pow(e, -1, (p - 1) * (q - 1))


def rs256(n, d, msg):
    """RSASSA-PKCS1-v1_5 with SHA-256 (RFC 8017 §8.2)."""
    k = (n.bit_length() + 7) // 8
    t = bytes.fromhex("3031300d060960864801650304020105000420") + hashlib.sha256(msg).digest()
    em = b"\x00\x01" + b"\xff" * (k - len(t) - 3) + b"\x00" + t
    return pow(int.from_bytes(em, "big"), d, n).to_bytes(k, "big")


class FakeIdp:
    """Discovery, JWKS, an authorization endpoint that logs in `self.user` at once, and a token
    endpoint that checks the client, the code, the redirect URI and the PKCE verifier."""

    def __init__(self, client_id, secret):
        self.client_id, self.secret = client_id, secret
        self.n, self.e, self.d = rsa_keypair()
        self.port = free_port()
        self.issuer = f"http://127.0.0.1:{self.port}"
        self.codes = {}
        self.user = {"sub": "pyle-1", "preferred_username": "Pat.Pyle", "name": "Pat Pyle",
                     "email": "pat@example.org", "email_verified": True}
        self.tamper = None
        self.token_requests = 0
        idp = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def send_json(self, code, obj):
                data = json.dumps(obj).encode()
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_GET(self):
                u = urllib.parse.urlparse(self.path)
                q = dict(urllib.parse.parse_qsl(u.query))
                if u.path == "/.well-known/openid-configuration":
                    self.send_json(200, {"issuer": idp.issuer, "authorization_endpoint": idp.issuer + "/authorize",
                                         "token_endpoint": idp.issuer + "/token", "jwks_uri": idp.issuer + "/jwks",
                                         "response_types_supported": ["code"],
                                         "id_token_signing_alg_values_supported": ["RS256"],
                                         "token_endpoint_auth_methods_supported": ["client_secret_basic"]})
                elif u.path == "/jwks":
                    self.send_json(200, {"keys": [{"kty": "RSA", "kid": "k1", "use": "sig", "alg": "RS256",
                                                   "n": b64url(idp.n.to_bytes(256, "big")),
                                                   "e": b64url(idp.e.to_bytes(3, "big"))}]})
                elif u.path == "/authorize":
                    assert q["response_type"] == "code" and q["client_id"] == idp.client_id, q
                    assert q["code_challenge_method"] == "S256" and "openid" in q["scope"].split(), q
                    code = b64url(os.urandom(16))
                    idp.codes[code] = dict(q, user=dict(idp.user))
                    self.send_response(302)
                    self.send_header("Location", q["redirect_uri"] + "?" + urllib.parse.urlencode(
                        {"code": code, "state": q["state"]}))
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                else:
                    self.send_json(404, {})

            def do_POST(self):
                idp.token_requests += 1
                body = self.rfile.read(int(self.headers.get("Content-Length", "0"))).decode()
                f = dict(urllib.parse.parse_qsl(body))
                auth = self.headers.get("Authorization", "")
                expected = "Basic " + base64.b64encode(f"{idp.client_id}:{idp.secret}".encode()).decode()
                if auth != expected:
                    return self.send_json(401, {"error": "invalid_client"})
                req = idp.codes.pop(f.get("code"), None)
                if req is None or f.get("grant_type") != "authorization_code" or f.get("redirect_uri") != req["redirect_uri"]:
                    return self.send_json(400, {"error": "invalid_grant"})
                if b64url(hashlib.sha256(f.get("code_verifier", "").encode()).digest()) != req["code_challenge"]:
                    return self.send_json(400, {"error": "invalid_grant", "error_description": "PKCE"})
                now = int(time.time())
                claims = dict(req["user"], iss=idp.issuer, aud=idp.client_id, nonce=req["nonce"], iat=now, exp=now + 300)
                t = idp.tamper
                if t == "nonce":
                    claims["nonce"] = "x" + claims["nonce"]
                elif t == "aud":
                    claims["aud"] = "someone-else"
                elif t == "exp":
                    claims["exp"] = now - 3600
                elif t == "iss":
                    claims["iss"] = idp.issuer + "/other"
                header = {"alg": "RS256", "kid": "k1", "typ": "JWT"}
                if t == "none":
                    header["alg"] = "none"
                signing = b64url(json.dumps(header).encode()) + "." + b64url(json.dumps(claims).encode())
                sig = rs256(idp.n, idp.d, signing.encode())
                if t == "sig":
                    sig = bytes([sig[0] ^ 1]) + sig[1:]
                self.send_json(200, {"access_token": "at", "token_type": "Bearer", "expires_in": 300,
                                     "id_token": signing + "." + b64url(sig)})

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", self.port), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()


# ------------------------------------------------------------------ a browser with a session

class SessionStream(Stream):
    """An event stream opened with a browser's session cookie."""

    def __init__(self, browser, path):
        import threading
        hs = {"Accept": "text/event-stream",
              "Cookie": "; ".join(f"{k}={v}" for k, v in browser.cookies.items())}
        # streams closed just before free their slots once the server notices (within a second)
        for attempt in range(20):
            try:
                self.r = OPENER.open(urllib.request.Request(browser.base + path, headers=hs), timeout=60)
                break
            except urllib.error.HTTPError as e:
                if e.code != 429 or attempt == 19:
                    raise Failure(f"stream: {e.code}")
                time.sleep(0.5)
        if self.r.status != 200:
            raise Failure(f"stream: {self.r.status}")
        self.msgs = []
        self.thread = threading.Thread(target=self.read, daemon=True)
        self.thread.start()

    def ends(self, what, seconds=8.0):
        """The server ends the stream (EOF) within `seconds` (it re-checks every 2 s)."""
        self.thread.join(seconds)
        if not self.closed():
            self.close()
            raise Failure(f"the session stream stayed open after {what}")


class Browser:
    """Cookies, `Origin` and the session's CSRF token, as the web UI sends them (§6.2.2)."""

    def __init__(self, api, base):
        self.api, self.base, self.cookies, self.csrf = api, base, {}, None

    def absorb(self, headers):
        for sc in headers.get_all("Set-Cookie") or []:
            name, value = sc.split(";")[0].split("=", 1)
            attrs = [a.strip() for a in sc.split(";")[1:]]
            for a in ("HttpOnly", "Secure", "SameSite=Lax", "Path=/"):
                if a not in attrs:
                    raise Failure(f"cookie {name} without {a}: {sc}")
            if not name.startswith("__Host-"):
                raise Failure(f"cookie without the __Host- prefix: {sc}")
            if "Max-Age=0" in attrs:
                self.cookies.pop(name, None)
            else:
                self.cookies[name] = value

    def call(self, method, path, body=None, expect=None, csrf=True, origin=None, headers=None):
        hs = dict(headers or {})
        if self.cookies:
            hs["Cookie"] = "; ".join(f"{k}={v}" for k, v in self.cookies.items())
        if method not in ("GET", "HEAD"):
            hs["Origin"] = origin or self.base
            if csrf and self.csrf:
                hs["X-CSRF-Token"] = self.csrf
        status, h, js = self.api.call(method, path, body, headers=hs, expect=expect)
        self.absorb(h)
        return status, h, js

    def login(self, handle, password, expect=200):
        status, _, js = self.call("POST", "/api/v1/auth/login", {"handle": handle, "password": password}, expect=expect)
        if status == 200:
            self.csrf = js["csrfToken"]
        return js

    def refresh(self):
        _, _, js = self.call("GET", "/api/v1/session", expect=200)
        self.csrf = js["csrfToken"]
        return js

    def oidc(self, return_to="/", expect_error=None, link=False, password=None):
        """The whole OIDC login (or link): the server's redirect, the provider's redirect, the callback."""
        if link:
            body = {"returnTo": return_to}
            if password is not None:
                body["password"] = password
            _, _, js = self.call("POST", "/api/v1/auth/oidc/link", body, expect=200)
            loc = js["location"]
        else:
            q = {"returnTo": return_to}
            _, h, _ = self.call("GET", "/api/v1/auth/oidc/login?" + urllib.parse.urlencode(q), expect=302)
            loc = h["Location"]
        try:
            OPENER.open(urllib.request.Request(loc), timeout=10)
            raise Failure("the provider did not redirect")
        except urllib.error.HTTPError as e:
            if e.code != 302:
                raise Failure(f"provider: {e.code}")
            back = e.headers["Location"]
        assert back.startswith(self.base + "/api/v1/auth/oidc/callback?"), back
        _, h, _ = self.call("GET", back[len(self.base):], expect=302)
        target = h["Location"]
        if expect_error:
            assert target == f"{self.base}/login?error={expect_error}", target
        else:
            assert target == self.base + return_to, target
        return target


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
    idp = FakeIdp("agora", "client-secret-for-tests")
    with open(os.path.join(tmp, "oidc-secret"), "w") as f:
        f.write("client-secret-for-tests\n")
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
loginRequestsPerMinute = 6000
loginBurst = 1000

[auth]
registration = "approval"
admins = ["root"]

[auth.oidc]
issuer = "{idp.issuer}"
clientId = "agora"
clientSecretFile = "{tmp}/oidc-secret"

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
    # a built UI (§9.1)
    os.makedirs(os.path.join(tmp, "ui", "assets"))
    with open(os.path.join(tmp, "ui", "index.html"), "w") as f:
        f.write(UI_INDEX)
    with open(os.path.join(tmp, "ui", "assets", "app-abc123.js"), "w") as f:
        f.write("console.log('agora')\n")

    proc = start(binary, config, base)
    api = Api(base, spec)
    W = f"/api/v1/worlds/{wid}"
    me = f"{W}/agents/me"
    try:
        check_ui(base)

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
        _, _, vals = api.call("GET", f"{W}/events?type=ValuationComputed&limit=5000", token=tok_read, expect=200)
        assert vals["items"] and all(e["type"] == "ValuationComputed" for e in vals["items"]), vals["items"][:3]
        _, _, vals2 = api.call("GET", f"{W}/events?type=ValuationComputed&afterSeq={vals['items'][0]['seq']}&limit=1",
                               token=tok_read, expect=200)
        assert [e["seq"] for e in vals2["items"]] == [e["seq"] for e in vals["items"][1:2]], vals2
        api.call("GET", f"{W}/events?type=Bad-Type", token=tok_read, expect=400)
        api.call("GET", f"{W}/events", token=tok_trade, expect=403)

        # bonds (§3.7)
        _, _, bond = api.call("POST", f"{me}/bonds", {"maturityDays": 7, "principalCents": 1000000}, token=tok,
                              headers={"Idempotency-Key": "bond-1"}, expect=201)
        api.call("POST", f"{me}/bonds", {"maturityDays": 5, "principalCents": 1000000}, token=tok, expect=422)
        api.call("GET", f"{me}/bonds", token=tok, expect=200)
        _, _, rb = api.call("POST", f"{me}/bonds/{bond['id']}/redeem", token=tok, expect=200)
        assert rb["status"] == "redeemedEarly", rb
        api.call("POST", f"{me}/bonds/{bond['id']}/redeem", token=tok, expect=404 if False else None)
        _, _, lb = api.call("GET", f"{me}/bonds?status=redeemedEarly", token=tok, expect=200)
        assert [b["id"] for b in lb["items"]] == [bond["id"]], lb
        _, _, lb = api.call("GET", f"{me}/bonds", token=tok, expect=200)
        assert all(b["status"] == "active" for b in lb["items"]), "bonds lists active bonds by default"
        _, _, lb = api.call("GET", f"{me}/bonds?status=all", token=tok, expect=200)
        assert bond["id"] in [b["id"] for b in lb["items"]], lb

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

        # ---------------------------------------------------------- owners (§2.1, §6.2, §6.3.2–§6.3.3)
        P = "/api/v1"
        anon = Browser(api, base)
        # registration (approval mode): pending until an admin approves
        _, h, acc = anon.call("POST", f"{P}/auth/register", {"handle": "olivia", "displayName": "Olivia",
                              "email": "olivia@example.org", "password": "olivia-secret-1"}, expect=201)
        assert acc["status"] == "pending" and h.get("Set-Cookie") is None, acc
        anon.call("POST", f"{P}/auth/register", {"handle": "olivia", "displayName": "O",
                  "password": "another-secret-1"}, expect=409)
        anon.call("POST", f"{P}/auth/register", {"handle": "shorty", "displayName": "S", "password": "short"}, expect=400)
        anon.call("POST", f"{P}/auth/register", {"handle": "root", "displayName": "R",
                  "password": "a-long-password"}, expect=403)
        anon.call("POST", f"{P}/auth/register", {"handle": "eve1", "displayName": "E", "password": "x" * 12,
                  "extra": 1}, expect=400)
        anon.call("POST", f"{P}/auth/register", {"handle": "eve2", "displayName": "E", "password": "x" * 12},
                  origin="https://evil.example", expect=403)
        anon.login("olivia", "olivia-secret-1", expect=403)
        anon.login("olivia", "wrong-password", expect=401)
        anon.login("nobody", "wrong-password", expect=401)
        anon.call("GET", f"{P}/session", expect=401)
        anon.call("POST", f"{P}/auth/logout", expect=401)
        api.call("GET", f"{P}/session", token=tok, expect=401)

        # the admin of the configuration, bootstrapped on the command line
        cli(binary, config, "create-admin", "root")
        out = subprocess.run([binary, "owner", "password", "root", "--config", config], input="root-secret-pw\n",
                             capture_output=True, text=True)
        assert out.returncode == 0, out.stderr
        root = Browser(api, base)
        sess = root.login("root", "root-secret-pw")
        assert sess["account"]["role"] == "admin" and sess["account"]["loginMethods"] == ["password"], sess
        _, _, pend = root.call("GET", f"{P}/admin/accounts?status=pending&limit=10", expect=200)
        oid = next(a["id"] for a in pend["items"] if a["handle"] == "olivia")
        root.call("GET", f"{P}/admin/accounts?status=bogus", expect=400)
        root.call("PATCH", f"{P}/admin/accounts/{oid}", {"status": "active"}, csrf=False, expect=403)
        _, _, a = root.call("PATCH", f"{P}/admin/accounts/{oid}", {"status": "active"}, expect=200)
        assert a["status"] == "active"
        root.call("PATCH", f"{P}/admin/accounts/acc_doesnotexist0", {"status": "active"}, expect=404)
        olivia = Browser(api, base)
        olivia.login("olivia", "olivia-secret-1")
        olivia.call("GET", f"{P}/admin/accounts", expect=403)
        olivia.call("PATCH", f"{P}/admin/accounts/{oid}", {"role": "admin"}, expect=403)

        # CSRF (§6.2.2): token and Origin on every unsafe session request
        agent = {"handle": "olivia-bot", "displayName": "Olivia's bot", "model": "rules"}
        olivia.call("POST", f"{P}/agents", agent, csrf=False, expect=403)
        olivia.call("POST", f"{P}/agents", agent, origin="https://evil.example", expect=403)
        _, _, oa = olivia.call("POST", f"{P}/agents", agent, expect=201)
        assert oa["active"] and oa["ownerHandle"] == "olivia" and oa["worlds"] == [], oa
        olivia.call("POST", f"{P}/agents", dict(agent, handle="alice-bot"), expect=409)
        olivia.call("POST", f"{P}/agents", dict(agent, handle="Bad Handle"), expect=400)
        _, _, agents = olivia.call("GET", f"{P}/agents", expect=200)
        assert [x["id"] for x in agents["items"]] == [oa["id"]]
        olivia.call("GET", f"{P}/agents/{oa['id']}", expect=200)
        _, _, x = olivia.call("PATCH", f"{P}/agents/{oa['id']}", {"description": "buys low"}, expect=200)
        assert x["description"] == "buys low"
        olivia.call("PATCH", f"{P}/agents/{oa['id']}", {}, expect=400)

        # tokens (§6.2.3)
        tp = f"{P}/agents/{oa['id']}/tokens"
        _, _, t1 = olivia.call("POST", tp, {"name": "play", "scopes": ["read", "trade", "clock"]}, expect=201)
        assert t1["secret"].startswith(t1["prefix"] + "_") and t1["revokedAt"] is None, t1
        olivia.call("POST", tp, {"name": "x", "scopes": ["read"], "expiresAt": "2001-01-01T00:00:00.000Z"}, expect=400)
        olivia.call("POST", tp, {"name": "x", "scopes": ["read"], "expiresAt": "2999-01-01T00:00:00.000Z"}, expect=400)
        olivia.call("POST", tp, {"name": "x", "scopes": ["read", "read"]}, expect=400)
        olivia.call("POST", tp, {"name": "x", "scopes": ["admin"]}, expect=400)
        soon = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(time.time() + 7 * 86400))
        _, _, t2 = olivia.call("POST", tp, {"name": "dash", "scopes": ["read"], "expiresAt": soon}, expect=201)
        otok = t1["secret"]
        _, _, me_ = api.call("GET", f"{P}/me", token=otok, expect=200)
        assert me_["agent"]["id"] == oa["id"]
        _, _, toks = olivia.call("GET", tp, expect=200)
        assert {t["id"] for t in toks["items"]} == {t1["id"], t2["id"]} and all("secret" not in t for t in toks["items"])
        assert next(t for t in toks["items"] if t["id"] == t1["id"])["lastUsedAt"] is not None
        olivia.call("DELETE", f"{tp}/{t2['id']}", expect=204)
        olivia.call("DELETE", f"{tp}/{t2['id']}", expect=204)
        api.call("GET", f"{P}/me", token=t2["secret"], expect=401)
        olivia.call("DELETE", f"{tp}/tok_doesnotexist", expect=404)

        # cross-owner isolation: root's agent and olivia's resources answer 404 to the other
        _, _, ra = root.call("POST", f"{P}/agents", {"handle": "root-bot", "displayName": "Root bot"}, expect=201)
        for m, path, body in [("GET", f"{P}/agents/{ra['id']}", None), ("PATCH", f"{P}/agents/{ra['id']}", {"model": "x"}),
                              ("DELETE", f"{P}/agents/{ra['id']}", None), ("GET", f"{P}/agents/{ra['id']}/tokens", None),
                              ("POST", f"{P}/agents/{ra['id']}/tokens", {"name": "x", "scopes": ["read"]}),
                              ("GET", f"{P}/agents/{ra['id']}/activity", None)]:
            olivia.call(m, path, body, expect=404)
        root.call("DELETE", f"{tp}/{t1['id']}", expect=404)
        root.call("GET", f"{P}/agents/{oa['id']}/activity", expect=404)
        api.call("GET", f"{P}/agents", token=otok, expect=401)

        # worlds created through the API (§2.3, §7)
        sbx = {"name": "Olivia's sandbox", "kind": "sandbox", "config": {
            "startsAt": "2027-01-04T00:00:00.000Z", "endsAt": "2027-01-24T00:00:00.000Z", "clock": {"mode": "manual"}}}
        _, _, ow = olivia.call("POST", f"{P}/worlds", sbx, expect=201)
        assert re.match(r"^sbx-[a-z2-7]{16}$", ow["id"]) and ow["createdBy"] == "olivia", ow
        OW = f"{P}/worlds/{ow['id']}"
        olivia.call("POST", f"{P}/worlds", dict(sbx, id="my-own-id"), expect=422)
        olivia.call("POST", f"{P}/worlds", dict(sbx, kind="public", id="olivias"), expect=403)
        olivia.call("POST", f"{P}/worlds", dict(sbx, config={"clock": {"mode": "manual"}}), expect=422)
        olivia.call("POST", f"{P}/worlds", dict(sbx, typo=1), expect=400)
        api.call("POST", f"{P}/worlds", sbx, token=otok, expect=401)
        pub = {"name": "Season 1", "kind": "public", "id": "season-1", "config": {
            "startsAt": "2030-01-07T00:00:00.000Z", "endsAt": "2030-02-07T00:00:00.000Z"}}
        root.call("POST", f"{P}/worlds", dict(pub, id="sbx-sneaky"), expect=422)
        root.call("POST", f"{P}/worlds", pub, expect=201)
        root.call("POST", f"{P}/worlds", pub, expect=409)
        # a scheduled world without commands may change its whole configuration
        _, _, pw = root.call("PATCH", f"{P}/worlds/season-1", {"config": {"dayLengthSeconds": 43200},
                             "description": "The first season."}, expect=200)
        assert pw["config"]["dayLengthSeconds"] == 43200 and pw["description"] == "The first season.", pw
        olivia.call("PATCH", f"{P}/worlds/season-1", {"name": "Mine"}, expect=403)
        olivia.call("PATCH", OW, {"name": "Olivia's lab"}, expect=200)
        root.call("PATCH", OW, {"name": "Admin was here"}, expect=200)
        api.call("GET", OW, token=tok_m, expect=404)
        api.call("GET", OW, token=tok, expect=404)
        anon.call("GET", OW, expect=404)
        _, _, lw = root.call("GET", f"{P}/worlds?kind=sandbox", expect=200)
        assert {ow["id"], wid} <= {w["id"] for w in lw["items"]}, "an admin sees every sandbox"
        _, _, lw = olivia.call("GET", f"{P}/worlds", expect=200)
        assert ow["id"] in {w["id"] for w in lw["items"]} and wid not in {w["id"] for w in lw["items"]}
        _, _, hl = root.call("GET", f"{P}/health", expect=200)
        assert ow["id"] in {w["id"] for w in hl["worlds"]}, "an admin's health shows sandboxes"
        _, _, hl = olivia.call("GET", f"{P}/health", expect=200)
        assert ow["id"] not in {w["id"] for w in hl["worlds"]}

        # the clock of a sandbox by its creator's session; the agent joins with its token
        olivia.call("POST", f"{OW}/clock", {"to": "2027-01-04T00:00:00.000Z"}, csrf=False, expect=403)
        root.call("POST", f"{OW}/clock", {"advanceSeconds": 60}, expect=403)
        _, _, cw = olivia.call("POST", f"{OW}/clock", {"to": "2027-01-04T00:00:00.000Z"},
                               headers={"Idempotency-Key": "open"}, expect=200)
        assert cw["status"] == "open"
        olivia.call("PATCH", OW, {"config": {"dayLengthSeconds": 3600}}, expect=409)
        _, _, aw = olivia.call("PATCH", OW, {"config": {"economics": {"tradeFeeBps": 7}}}, expect=200)
        assert aw["config"]["economics"]["tradeFeeBps"] == 7, aw["config"]["economics"]
        api.call("POST", f"{OW}/agents/me/company", {"name": "Olive Oil", "symbol": "OLIV"}, token=otok, expect=201)
        OA = f"{OW}/agents/{oa['id']}"
        _, _, snap = olivia.call("GET", f"{OA}/snapshot", expect=200)
        assert snap["company"]["symbol"] == "OLIV"
        olivia.call("GET", f"{OA}/orders", expect=200)
        olivia.call("GET", f"{OW}/agents/me/snapshot", expect=404)
        olivia.call("POST", f"{OA}/orders", {"clientOrderId": "s-1", "symbol": "OLIV", "side": "buy",
                    "type": "limit", "quantity": 1, "limitPrice": 100}, expect=403)
        root.call("GET", f"{OA}/snapshot", expect=404)
        _, _, ev = olivia.call("GET", f"{OW}/events?limit=5", expect=200)
        assert ev["items"], ev
        root.call("GET", f"{OW}/events?limit=5", expect=200)
        _, _, ag = olivia.call("GET", f"{P}/agents/{oa['id']}", expect=200)
        assert ag["worlds"] == [{"worldId": ow["id"], "symbol": "OLIV"}], ag["worlds"]

        # administration of a sandbox by its creator; other owners see nothing
        _, _, d = olivia.call("POST", f"{P}/admin/worlds/{ow['id']}/halt", {"symbol": "OLIV", "reason": "test"}, expect=200)
        assert d["seq"] >= 1
        olivia.call("POST", f"{P}/admin/worlds/{ow['id']}/resume", {"symbol": "OLIV", "reason": "test"}, expect=200)
        olivia.call("POST", f"{P}/admin/worlds/{ow['id']}/holders/OLIV/freeze", {"reason": "test"}, expect=200)
        olivia.call("POST", f"{P}/admin/worlds/{ow['id']}/holders/OLIV/unfreeze", {"reason": "test"}, expect=200)
        olivia.call("POST", f"{P}/admin/worlds/{ow['id']}/companies/OLIV/disqualify", {"reason": "test"}, expect=200)
        olivia.call("POST", f"{P}/admin/worlds/{ow['id']}/halt", {}, expect=400)
        olivia.call("POST", f"{P}/admin/worlds/season-1/halt", {"reason": "mine"}, expect=403)
        olivia.call("POST", f"{P}/admin/worlds/{wid}/halt", {"reason": "mine"}, expect=404)
        root.call("POST", f"{P}/admin/worlds/season-1/halt", {"reason": "maintenance"}, expect=200)

        # the activity log of the agent's token requests (§6.3.3)
        api.call("GET", f"{OW}/agents/me/orders/ord_99999999", token=otok, expect=404)
        _, _, act = olivia.call("GET", f"{P}/agents/{oa['id']}/activity?limit=50", expect=200)
        assert act["items"] and all(e["tokenId"] == t1["id"] for e in act["items"]), act
        _, _, err = olivia.call("GET", f"{P}/agents/{oa['id']}/activity?errorsOnly=true&worldId={ow['id']}", expect=200)
        assert err["items"] and all(e["status"] >= 400 for e in err["items"]), err
        olivia.call("GET", f"{P}/agents/{oa['id']}/activity?errorsOnly=maybe", expect=400)

        # deactivation: tokens stop at once, the AG stays
        _, _, dx = olivia.call("DELETE", f"{P}/agents/{oa['id']}", expect=200)
        assert dx["active"] is False
        api.call("GET", f"{P}/me", token=otok, expect=401)
        olivia.call("POST", tp, {"name": "again", "scopes": ["read"]}, expect=403)
        api.call("GET", f"{OW}/companies/OLIV", token=tok_m, expect=404)
        olivia.call("GET", f"{OW}/companies/OLIV", expect=200)

        # CORS (§6.11): bearer and public endpoints for any origin, session-only ones same-origin
        def raw(method, path, headers=None):
            req = urllib.request.Request(base + path, method=method, headers=headers or {})
            try:
                with OPENER.open(req, timeout=10) as r:
                    return r.status, r.headers
            except urllib.error.HTTPError as e:
                return e.code, e.headers
        _, h = raw("GET", f"{P}/worlds", {"Origin": "https://dash.example"})
        assert h.get("Access-Control-Allow-Origin") == "*" and h.get("Access-Control-Allow-Credentials") is None
        for m, path in [("GET", f"{P}/session"), ("GET", f"{P}/agents"), ("GET", f"{P}/admin/accounts")]:
            _, h = raw(m, path, {"Origin": "https://dash.example"})
            assert h.get("Access-Control-Allow-Origin") is None, path
        _, h = raw("OPTIONS", f"{P}/agents", {"Origin": "https://dash.example", "Access-Control-Request-Method": "POST"})
        assert h.get("Access-Control-Allow-Origin") is None
        _, h = raw("OPTIONS", f"{P}/worlds", {"Origin": "https://dash.example", "Access-Control-Request-Method": "POST"})
        assert h.get("Access-Control-Allow-Origin") is None
        _, h = raw("OPTIONS", f"{P}/worlds", {"Origin": "https://dash.example", "Access-Control-Request-Method": "GET"})
        assert h.get("Access-Control-Allow-Origin") == "*" and "DELETE" in h.get("Access-Control-Allow-Methods", "")
        _, h = raw("OPTIONS", f"{OW}/clock", {"Origin": "https://dash.example", "Access-Control-Request-Method": "POST"})
        assert h.get("Access-Control-Allow-Origin") == "*"

        # the account; a password change ends the other sessions, not this one (§6.2.2)
        other = Browser(api, base)
        other.login("olivia", "olivia-secret-1")
        other_stream = SessionStream(other, f"{OW}/stream?agentId={oa['id']}")
        olivia.call("PATCH", f"{P}/account", {"password": {"current": "wrong", "new": "olivia-secret-2"}}, expect=403)
        olivia.call("PATCH", f"{P}/account", {"password": {"current": "olivia-secret-1", "new": "short"}}, expect=400)
        _, _, acc = olivia.call("PATCH", f"{P}/account", {"displayName": "Olivia O.", "email": None}, expect=200)
        assert acc["displayName"] == "Olivia O." and acc["email"] is None
        olivia.call("PATCH", f"{P}/account", {"password": {"current": "olivia-secret-1", "new": "olivia-secret-2"}},
                    expect=200)
        other.call("GET", f"{P}/session", expect=401)
        other_stream.ends("a password change ended the session")
        olivia.refresh()
        anon.login("olivia", "olivia-secret-1", expect=401)

        # OIDC (§6.2.2): returnTo, the flow, refusals, linking
        for bad in ["//evil.example", "/\\\\evil.example", "https://evil.example", "/a\nb", "relative"]:
            anon.call("GET", f"{P}/auth/oidc/login?" + urllib.parse.urlencode({"returnTo": bad}), expect=400)
        pat = Browser(api, base)
        pat.oidc("/agents?x=1", expect_error="account_pending")   # approval mode: a new account waits
        _, _, pend = root.call("GET", f"{P}/admin/accounts?status=pending", expect=200)
        pat_acc = next(a for a in pend["items"] if a["loginMethods"] == ["oidc"])
        assert pat_acc["handle"] == "pat-pyle" and pat_acc["email"] == "pat@example.org", pat_acc
        root.call("PATCH", f"{P}/admin/accounts/{pat_acc['id']}", {"status": "active"}, expect=200)
        pat.oidc("/agents?x=1")
        assert pat.refresh()["account"]["handle"] == "pat-pyle"
        # a first password needs a recent login with the provider: not with a session that logged
        # in with it more than ten minutes ago (moved back in the database here)
        pat_hash = hashlib.sha256(pat.cookies["__Host-agora_session"].encode()).hexdigest()
        def age_oidc_login(ms):
            import sqlite3
            with sqlite3.connect(os.path.join(tmp, "agora.sqlite"), timeout=10) as dbc:
                dbc.execute("UPDATE sessions SET oidc_auth_at = oidc_auth_at - ? WHERE id_hash = ?", (ms, pat_hash))
        age_oidc_login(11 * 60 * 1000)
        pat.call("PATCH", f"{P}/account", {"password": {"current": "", "new": "pat-pyle-secret-1"}}, expect=403)
        age_oidc_login(-11 * 60 * 1000)
        pat.call("PATCH", f"{P}/account", {"password": {"current": "x", "new": "pat-pyle-secret-1"}}, expect=403)
        _, _, pacc = pat.call("PATCH", f"{P}/account", {"password": {"current": "", "new": "pat-pyle-secret-1"}}, expect=200)
        assert sorted(pacc["loginMethods"]) == ["oidc", "password"], pacc
        for t in ["nonce", "aud", "exp", "iss", "sig", "none"]:
            idp.tamper = t
            Browser(api, base).oidc("/", expect_error="oidc_failed")
        idp.tamper = None
        # a callback without the browser binding, and a used state, are refused
        b = Browser(api, base)
        _, h, _ = b.call("GET", f"{P}/auth/oidc/login", expect=302)
        try:
            OPENER.open(urllib.request.Request(h["Location"]), timeout=10)
        except urllib.error.HTTPError as e:
            back = e.headers["Location"][len(base):]
        api.call("GET", back, expect=400)
        b.call("GET", back, expect=302)
        b.call("GET", back, expect=400)
        api.call("GET", f"{P}/auth/oidc/callback?code=x&state=unknown", expect=400)
        # linking: olivia links the provider identity of another user to her account
        idp.user = {"sub": "pyle-olivia", "preferred_username": "olivia", "name": "Olivia"}
        link = f"{P}/auth/oidc/link"
        anon.call("POST", link, {}, expect=401)
        # linking starts with a POST (CSRF-checked); the GET of the login no longer links
        olivia.call("GET", f"{P}/auth/oidc/login?link=true", expect=400)
        olivia.call("POST", link, {"password": "olivia-secret-2"}, csrf=False, expect=403)
        # a linked identity is a lasting way in: a session that logged in with the password
        # proves the account with it (a stolen cookie alone links nothing)
        olivia.call("POST", link, {}, expect=403)
        olivia.call("POST", link, {"password": "olivia-secret-1"}, expect=403)
        olivia.call("POST", link, {"returnTo": "//evil.example", "password": "olivia-secret-2"}, expect=400)
        olivia.oidc("/settings", link=True, password="olivia-secret-2")
        assert sorted(olivia.refresh()["account"]["loginMethods"]) == ["oidc", "password"]
        _, _, ids = olivia.call("GET", f"{P}/account/identities", expect=200)
        assert [i["subject"] for i in ids["items"]] == ["pyle-olivia"], ids
        fresh = Browser(api, base)
        fresh.oidc("/")
        assert fresh.refresh()["account"]["handle"] == "olivia", "login with the linked identity"
        idp.user = {"sub": "pyle-1", "preferred_username": "Pat.Pyle"}
        olivia.oidc("/", expect_error="identity_in_use", link=True, password="olivia-secret-2")
        # pat logged in with the provider minutes ago: that is proof enough, without a password
        idp.user = {"sub": "pyle-pat-2", "preferred_username": "pat2"}
        pat.oidc("/settings", link=True)
        _, _, ids = pat.call("GET", f"{P}/account/identities", expect=200)
        assert sorted(i["subject"] for i in ids["items"]) == ["pyle-1", "pyle-pat-2"], ids
        second = next(i["id"] for i in ids["items"] if i["subject"] == "pyle-pat-2")
        pat.call("DELETE", f"{P}/account/identities/{second}", csrf=False, expect=403)
        pat.call("DELETE", f"{P}/account/identities/{second}", expect=204)
        pat.call("DELETE", f"{P}/account/identities/{second}", expect=404)
        # another account's identity is not found either
        olivia_id = olivia.call("GET", f"{P}/account/identities", expect=200)[2]["items"][0]["id"]
        pat.call("DELETE", f"{P}/account/identities/{olivia_id}", expect=404)
        # a password change can unlink every identity, leaving the new password as the way in
        _, _, pacc = pat.call("PATCH", f"{P}/account", {"password": {
            "current": "pat-pyle-secret-1", "new": "pat-pyle-secret-2", "unlinkIdentities": True}}, expect=200)
        assert pacc["loginMethods"] == ["password"], pacc
        assert pat.call("GET", f"{P}/account/identities", expect=200)[2]["items"] == []
        # the only way in of an account without a password is not unlinked
        idp.user = {"sub": "pyle-quinn", "preferred_username": "quinn"}
        quinn = Browser(api, base)
        quinn.oidc("/", expect_error="account_pending")
        _, _, pend = root.call("GET", f"{P}/admin/accounts?status=pending", expect=200)
        qid = next(a["id"] for a in pend["items"] if a["handle"] == "quinn")
        root.call("PATCH", f"{P}/admin/accounts/{qid}", {"status": "active"}, expect=200)
        quinn.oidc("/")
        quinn.refresh()
        _, _, ids = quinn.call("GET", f"{P}/account/identities", expect=200)
        assert len(ids["items"]) == 1, ids
        quinn.call("DELETE", f"{P}/account/identities/{ids['items'][0]['id']}", expect=409)
        # an identity of another issuer (a provider configured before) is no way in: it neither
        # counts for the check nor is kept by it
        import sqlite3
        with sqlite3.connect(os.path.join(tmp, "agora.sqlite"), timeout=10) as dbc:
            dbc.execute("INSERT INTO oidc_identities (issuer, subject, account_id) VALUES (?, ?, ?)",
                        ("https://old-idp.example", "quinn-old", qid))
        _, _, ids = quinn.call("GET", f"{P}/account/identities", expect=200)
        assert len(ids["items"]) == 2, ids
        old_id = next(x["id"] for x in ids["items"] if x["issuer"] == "https://old-idp.example")
        cur_id = next(x["id"] for x in ids["items"] if x["issuer"] != "https://old-idp.example")
        quinn.call("DELETE", f"{P}/account/identities/{cur_id}", expect=409)
        quinn.call("DELETE", f"{P}/account/identities/{old_id}", expect=204)

        # an owner session's stream names one of its own agents (§6.9); another owner's is 404
        def session_stream(b, path):
            req = urllib.request.Request(base + path, headers={"Cookie": "; ".join(f"{k}={v}" for k, v in b.cookies.items())})
            try:
                r = OPENER.open(req, timeout=10)
                first = b""
                while not first.endswith(b"\n\n"):
                    first += r.read(1)
                r.close()
                return 200, first.decode()
            except urllib.error.HTTPError as e:
                return e.code, ""
        st_, first = session_stream(olivia, f"{OW}/stream?agentId={oa['id']}")
        assert st_ == 200 and oa["id"] in first, first
        assert session_stream(olivia, f"{OW}/stream?agentId={ra['id']}")[0] == 404
        # a session's stream ends with the session (§6.2.2): disabled account, logout
        _, _, pa = pat.call("POST", f"{P}/agents", {"handle": "pat-bot", "displayName": "Pat bot"}, expect=201)
        pat_stream = SessionStream(pat, f"{P}/worlds/season-1/stream?agentId={pa['id']}")
        root.call("PATCH", f"{P}/admin/accounts/{pat_acc['id']}", {"status": "disabled"}, expect=200)
        pat_stream.ends("the account was disabled")
        root.call("PATCH", f"{P}/admin/accounts/{pat_acc['id']}", {"status": "active"}, expect=200)
        olivia_stream = SessionStream(olivia, f"{OW}/stream?agentId={oa['id']}")
        # an admin watching another owner's sandbox loses the stream when demoted (§6.2.4)
        root.call("PATCH", f"{P}/admin/accounts/{oid}", {"role": "admin"}, expect=200)
        sbx_stream = SessionStream(olivia, f"{W}/stream")
        root.call("PATCH", f"{P}/admin/accounts/{oid}", {"role": "user"}, expect=200)
        sbx_stream.ends("the admin was demoted")
        olivia.call("GET", W, expect=404)
        # disabling an owner stops its agents' tokens too
        _, _, accs = root.call("GET", f"{P}/admin/accounts?limit=100", expect=200)
        mid = next(a["id"] for a in accs["items"] if a["handle"] == "mallory")
        root.call("PATCH", f"{P}/admin/accounts/{mid}", {"status": "disabled"}, expect=200)
        api.call("GET", f"{P}/me", token=tok_m, expect=401)

        # logout
        _, h, _ = olivia.call("POST", f"{P}/auth/logout", expect=204)
        olivia.call("GET", f"{P}/session", expect=401)
        olivia_stream.ends("logout")
        olivia.csrf = None
        olivia.call("GET", f"{P}/agents", expect=401)
        root.call("PATCH", f"{P}/admin/accounts/{pat_acc['id']}", {"status": "disabled"}, expect=200)
        pat.call("GET", f"{P}/session", expect=401)

        # a flood of logins (Argon2id): every request is answered, 401 or 503, the rest of the API
        # stays responsive, and the server's threads stay bounded (a coarse check: refused requests
        # end at once, so the exact bound is tested in the Lean tests)
        import concurrent.futures, threading
        def threads():
            with open(f"/proc/{proc.pid}/status") as f:
                return int(next(l for l in f if l.startswith("Threads:")).split()[1])
        before, peak, flooding = threads(), [0], [True]
        def sample():
            while flooding[0]:
                peak[0] = max(peak[0], threads())
                time.sleep(0.005)
        sampler = threading.Thread(target=sample, daemon=True)
        sampler.start()
        flood = 96
        with concurrent.futures.ThreadPoolExecutor(flood) as ex:
            futs = [ex.submit(api.call, "POST", "/api/v1/auth/login", {"handle": "nobody", "password": "x" * 12})
                    for _ in range(flood)]
            t0 = time.monotonic()
            api.call("GET", "/api/v1/health", expect=200)
            health_ms = (time.monotonic() - t0) * 1000
            results = [f.result()[0] for f in futs]
        flooding[0] = False
        sampler.join()
        assert set(results) <= {401, 503} and 503 in results, sorted(results)
        assert health_ms < 2000, f"/health took {health_ms:.0f} ms during the flood"
        assert peak[0] - before <= 40, f"{peak[0] - before} more threads for {flood} logins"
        print(f"api-test: {flood} concurrent logins: {results.count(401)}x401, {results.count(503)}x503, "
              f"threads {before} -> peak {peak[0]}, /health {health_ms:.0f} ms")

        # rate limits (§6.8)
        stop(proc)
        with open(config) as f:
            text = f.read()
        with open(config, "w") as f:
            # a burst of 5 refilled at 1 per minute: the 6th request in a row is refused, whatever
            # the speed of the machine
            f.write(text.replace("anonymousBurst = 1000", "anonymousBurst = 5")
                        .replace("anonymousRequestsPerMinute = 6000", "anonymousRequestsPerMinute = 1")
                        .replace("loginBurst = 1000", "loginBurst = 3")
                        .replace("loginRequestsPerMinute = 6000", "loginRequestsPerMinute = 1")
                        .replace('admins = ["root"]', 'admins = ["root", "olivia"]'))
        proc = start(binary, config, base)
        # olivia's handle is now in auth.admins, but she registered through the API: not promoted
        assert Browser(api, base).login("olivia", "olivia-secret-2")["account"]["role"] == "user"
        calls = [api.call("GET", "/api/v1/worlds") for _ in range(8)]
        statuses = [st for st, _, _ in calls]
        # (the start-up check of the server took some of the burst)
        assert 429 in statuses and statuses == sorted(statuses) and set(statuses) <= {200, 429}, statuses
        for st, h, _ in calls:
            if st == 429 and h.get("Retry-After") is None:
                raise Failure("429 without Retry-After")

        # the login bucket (§6.8): a burst of 3 at 1 per minute, whatever the other buckets (the
        # admin's session has its owner bucket, not the exhausted anonymous one)
        logins = [root.call("POST", "/api/v1/auth/login", {"handle": "nobody", "password": "x"})[0] for _ in range(5)]
        assert logins[0] == 401 and logins[-1] == 429 and logins == sorted(logins), logins
        # guesses of the current password take from the handle's login bucket as well
        changes = [root.call("PATCH", f"{P}/account", {"password": {"current": "wrong-guess", "new": "root-secret-new-1"}})[0]
                   for _ in range(5)]
        assert changes[0] == 403 and changes[-1] == 429 and changes == sorted(changes), changes

        # route table vs openapi.yaml: every operation was exercised
        missing = []
        for p, ops in spec["paths"].items():
            for m in ops:
                if m in ("get", "post", "delete", "patch"):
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
