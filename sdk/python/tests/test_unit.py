"""Unit tests of the SDK without an agora server: the price grid, the order checks, retries,
rate-limit handling and the event stream against a small fake HTTP server."""

import http.server
import json
import os
import sys
import threading
import time
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "src"))

from agora_sdk import (AgoraClient, DecisionSnapshot, RateLimited, RetryPolicy, RuleViolation,  # noqa: E402
                       TransportError, Unauthenticated, check_order, round_down, round_up, tick)
from agora_sdk.models import PATHS  # noqa: E402

PROBLEM = "application/problem+json"


class Fake:
    """A scripted HTTP server: `script` is a list of handlers `(handler) -> None`, used in order;
    every request is recorded."""

    def __init__(self):
        self.script = []
        self.requests = []
        fake = self

        class H(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *a):
                pass

            def handle_any(self):
                n = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(n) if n else b""
                fake.requests.append((self.command, self.path, dict(self.headers), body))
                step = fake.script.pop(0) if fake.script else (lambda h: h.reply(500, {"code": "internal"}))
                step(self)

            do_GET = do_POST = do_DELETE = handle_any

            def reply(self, status, obj, headers=None, ctype=None):
                data = json.dumps(obj).encode()
                self.send_response(status)
                self.send_header("Content-Type", ctype or ("application/json" if status < 400 else PROBLEM))
                self.send_header("Content-Length", str(len(data)))
                self.send_header("RateLimit-Limit", "30")
                self.send_header("RateLimit-Remaining", "7")
                self.send_header("RateLimit-Reset", "2")
                for k, v in (headers or {}).items():
                    self.send_header(k, v)
                self.end_headers()
                self.wfile.write(data)

            def drop(self):
                self.close_connection = True
                self.connection.close()

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()


def problem(status, code):
    return {"type": f"https://agora.invalid/errors/{code}", "title": code, "status": status, "code": code,
            "requestId": "req_1", "detail": f"{code} happened"}


ORDER = {"id": "ord_aaaaaaaa", "status": "open"}


class PriceGridTest(unittest.TestCase):
    def test_ticks(self):
        self.assertEqual([tick(1), tick(9999), tick(10000), tick(99995), tick(100000)], [1, 1, 5, 5, 10])
        self.assertEqual(round_down(10004), 10000)
        self.assertEqual(round_up(10001), 10005)
        self.assertEqual(round_up(99996), 100000)
        self.assertEqual(round_down(100009), 100000)
        self.assertEqual(round_up(0), 1)


def snap(**over):
    s = {
        "seq": 10,
        "world": {"id": "sbx-x", "status": "open", "mode": "call", "worldTime": "2027-01-04T00:05:00.000Z",
                  "dayLengthSeconds": 86400, "endsAt": "2027-01-24T00:00:00.000Z",
                  "schedule": {"nextAuction": {"kind": "call", "scheduledAt": "2027-01-04T00:10:00.000Z",
                                               "randomEndSeconds": 30, "cancelLockAt": "2027-01-04T00:09:00.000Z"},
                               "nextValuationAt": None, "nextDayAt": None}},
        "company": {"symbol": "MINE", "treasury": 0, "frozen": False},
        "account": {"cashCents": 100000, "reservedCashCents": 0, "availableCashCents": 100000, "navCents": 100000},
        "positions": [{"symbol": "ACME", "quantity": 50, "reservedQuantity": 20, "markPrice": 1000,
                       "valuationPrice": 1000, "valueCents": 50000}],
        "bonds": [], "openOrders": [], "recentFills": [],
        "market": [{"symbol": "ACME", "refPrice": 1000, "phase": "callAuction", "restricted": False,
                    "stakeRoom": 500, "outstanding": 100000},
                   {"symbol": "MINE", "refPrice": 1000, "phase": "callAuction", "restricted": False,
                    "stakeRoom": 0, "outstanding": 100000}],
        "bondRates": [], "fees": {"tradeFeeBps": 10, "orderFeeCents": 0},
        "limits": {"openOrders": 0, "maxOpenOrders": 100, "rateLimitRemaining": 10, "orderRateLimitRemaining": 10},
    }
    s.update(over)
    return s


class CheckOrderTest(unittest.TestCase):
    rules = {"orderCollarBps": 5000, "maxOrderQty": 1000000, "marketProtectionBps": 500}

    def codes(self, order, s=None):
        return [p.code for p in check_order(s or snap(), order, self.rules)]

    def test_ok(self):
        self.assertEqual(self.codes({"symbol": "ACME", "side": "buy", "type": "limit", "quantity": 99,
                                     "limitPrice": 1000}), [])
        self.assertEqual(self.codes({"symbol": "ACME", "side": "sell", "type": "limit", "quantity": 30,
                                     "limitPrice": 1001}), [])

    def test_problems(self):
        self.assertEqual(self.codes({"symbol": "ACME", "side": "buy", "type": "limit", "quantity": 100,
                                     "limitPrice": 1000}), ["insufficient_cash"])  # 100 · 1001 > 100 000
        self.assertEqual(self.codes({"symbol": "ACME", "side": "sell", "type": "limit", "quantity": 31,
                                     "limitPrice": 1000}), ["insufficient_shares"])
        self.assertEqual(self.codes({"symbol": "ACME", "side": "buy", "type": "limit", "quantity": 1,
                                     "limitPrice": 1600}), ["price_outside_collar"])
        self.assertEqual(self.codes({"symbol": "NOPE", "side": "buy", "type": "limit", "quantity": 1,
                                     "limitPrice": 1000}), ["symbol_not_listed"])
        self.assertIn("invalid_tick", self.codes({"symbol": "ACME", "side": "buy", "type": "limit", "quantity": 1,
                                                  "limitPrice": 10001}))
        s = snap(openOrders=[{"symbol": "ACME", "side": "sell", "status": "open", "quantity": 20,
                              "filledQuantity": 0}])
        self.assertEqual(self.codes({"symbol": "ACME", "side": "buy", "type": "limit", "quantity": 1,
                                     "limitPrice": 1000}, s), ["two_sided_orders"])
        full = snap(market=[{"symbol": "ACME", "refPrice": 1000, "phase": "callAuction", "restricted": False,
                             "stakeRoom": 500, "crossHoldingRoom": 40, "outstanding": 100000}])
        self.assertEqual(self.codes({"symbol": "ACME", "side": "buy", "type": "limit", "quantity": 41,
                                     "limitPrice": 1000}, full), ["cross_holding_limit"])
        self.assertEqual(self.codes({"symbol": "ACME", "side": "buy", "type": "limit", "quantity": 40,
                                     "limitPrice": 1000}, full), [])
        self.assertEqual(self.codes({"symbol": "MINE", "side": "sell", "type": "limit", "quantity": 1,
                                     "limitPrice": 1000}), ["insufficient_shares"])

    def test_snapshot_helper(self):
        d = DecisionSnapshot(snap(), self.rules)
        self.assertEqual(d.own_symbol, "MINE")
        self.assertEqual(d.free_shares("ACME"), 30)
        self.assertEqual([m["symbol"] for m in d.tradable()], ["ACME"])
        self.assertFalse(d.cancel_locked())
        self.assertEqual(d.seconds_until_next_auction(), 300)
        self.assertIn('"symbol":"ACME"', d.to_prompt())


class RetryTest(unittest.TestCase):
    def setUp(self):
        self.fake = Fake()
        self.sleeps = []
        self.client = AgoraClient(self.fake.url, "agora_tok_x_y", world="sbx-x", timeout=2,
                                  sleep=self.sleeps.append)

    def tearDown(self):
        self.fake.close()

    def test_rate_limited_waits_retry_after(self):
        self.fake.script = [lambda h: h.reply(429, problem(429, "rate_limited"), {"Retry-After": "3"}),
                            lambda h: h.reply(201, ORDER)]
        o = self.client.place_order("ACME", "buy", 1, limit_price=1000)
        self.assertEqual(o["id"], ORDER["id"])
        self.assertEqual(self.sleeps, [3.0])
        self.assertEqual(self.client.rate_limit.remaining, 7)
        bodies = [json.loads(r[3]) for r in self.fake.requests]
        self.assertEqual(bodies[0]["clientOrderId"], bodies[1]["clientOrderId"])

    def test_retry_after_too_long_raises(self):
        self.client.retry = RetryPolicy(max_retry_after=5)
        self.fake.script = [lambda h: h.reply(429, problem(429, "rate_limited"), {"Retry-After": "60"})]
        with self.assertRaises(RateLimited) as cm:
            self.client.me()
        self.assertEqual(cm.exception.retry_after, 60)
        self.assertEqual(cm.exception.code, "rate_limited")

    def test_lost_answer_resends_the_same_order(self):
        # the connection breaks before an answer: the order is resent with the same clientOrderId,
        # and the server's idempotent replay answers 200
        self.fake.script = [lambda h: h.drop(),
                            lambda h: h.reply(200, ORDER, {"Idempotent-Replayed": "true"})]
        o = self.client.place_order("ACME", "buy", 1, limit_price=1000, client_order_id="mine-1")
        self.assertEqual(o["id"], ORDER["id"])
        self.assertTrue(self.client.last_response.replayed)
        ids = [json.loads(r[3])["clientOrderId"] for r in self.fake.requests]
        self.assertEqual(ids, ["mine-1", "mine-1"])

    def test_writes_carry_idempotency_keys(self):
        self.fake.script = [lambda h: h.reply(503, problem(503, "unavailable")),
                            lambda h: h.reply(201, {"id": "bnd_aaaaaaaa"})]
        self.client.buy_bond(7, 100000)
        keys = [r[2].get("Idempotency-Key") for r in self.fake.requests]
        self.assertTrue(keys[0] and keys[0] == keys[1], keys)

    def test_no_resend_without_idempotency(self):
        self.fake.script = [lambda h: h.drop()]
        with self.assertRaises(TransportError):
            self.client.request("POST", "/x", body={"a": 1}, idempotent=False)
        self.assertEqual(len(self.fake.requests), 1)

    def test_errors(self):
        self.fake.script = [lambda h: h.reply(422, dict(problem(422, "insufficient_cash"), field="quantity"))]
        with self.assertRaises(RuleViolation) as cm:
            self.client.place_order("ACME", "buy", 1, limit_price=1000)
        e = cm.exception
        self.assertEqual((e.status, e.code, e.field, e.request_id), (422, "insufficient_cash", "quantity", "req_1"))
        self.assertIn("insufficient_cash happened", str(e))
        self.fake.script = [lambda h: h.reply(401, problem(401, "unauthenticated"))]
        with self.assertRaises(Unauthenticated):
            self.client.me()


class PathEncodingTest(unittest.TestCase):
    """Every path parameter is one percent-encoded segment, like the TypeScript client's."""

    def setUp(self):
        self.fake = Fake()
        self.client = AgoraClient(self.fake.url, "agora_tok_x_y", world="sbx-x", timeout=2,
                                  retry=RetryPolicy(max_attempts=1))

    def tearDown(self):
        self.fake.close()

    def path(self, call):
        self.fake.script = [lambda h: h.reply(200, {"id": "x", "config": {"rules": {}}})]
        call()
        return self.fake.requests[-1][1]

    def test_dot_dot_inputs_stay_in_their_segment(self):
        c = self.client
        agent = "/api/v1/worlds/sbx-x/agents/me"
        cases = [
            (lambda: c.order("../../../../../../health"), f"{agent}/orders/..%2F..%2F..%2F..%2F..%2F..%2Fhealth"),
            (lambda: c.cancel_order("../x"), f"{agent}/orders/..%2Fx"),
            (lambda: c.order_by_client_id("a/b?c"), f"{agent}/orders/by-client-id/a%2Fb%3Fc"),
            (lambda: c.redeem_bond("../../company/liquidation"), f"{agent}/bonds/..%2F..%2Fcompany%2Fliquidation/redeem"),
            (lambda: c.company("x/../.."), "/api/v1/worlds/sbx-x/companies/x%2F..%2F.."),
            (lambda: c.executions("../a"), "/api/v1/worlds/sbx-x/companies/..%2Fa/executions"),
            (lambda: c.candles("a#b"), "/api/v1/worlds/sbx-x/companies/a%23b/candles?interval=1h"),
            (lambda: c.auction("../../health"), "/api/v1/worlds/sbx-x/auctions/..%2F..%2Fhealth"),
            (lambda: c.get_world("../../health#"), "/api/v1/worlds/..%2F..%2Fhealth%23"),
        ]
        for call, want in cases:
            self.assertEqual(self.path(call), want)
        for bad in (lambda: c.order(".."), lambda: c.book("."), lambda: c.auction(""),
                    lambda: c.get_world("..")):
            with self.assertRaises(ValueError):
                bad()


class StreamTest(unittest.TestCase):
    def setUp(self):
        self.fake = Fake()
        self.client = AgoraClient(self.fake.url, "agora_tok_x_y", world="sbx-x", timeout=2)

    def tearDown(self):
        self.fake.close()

    @staticmethod
    def sse(messages):
        def step(h):
            h.send_response(200)
            h.send_header("Content-Type", "text/event-stream")
            h.send_header("Connection", "close")
            h.end_headers()
            h.wfile.write(b": keep-alive\n\n")
            for mid, ev, data in messages:
                if mid:
                    h.wfile.write(f"id: {mid}\n".encode())
                h.wfile.write(f"event: {ev}\ndata: {json.dumps(data)}\n\n".encode())
            h.wfile.flush()
            h.close_connection = True
        return step

    def test_resume_and_stop_on_revocation(self):
        self.fake.script = [
            self.sse([(None, "hello", {"type": "hello"}), ("5.0", "order", {"type": "order"}),
                      ("5.1", "fill", {"type": "fill"})]),
            self.sse([(None, "hello", {"type": "hello"}), ("6.0", "ledger", {"type": "ledger"})]),
            lambda h: h.reply(401, problem(401, "unauthenticated")),
        ]
        got = []
        stream = self.client.stream(min_backoff=0.01, max_backoff=0.05)
        with self.assertRaises(Unauthenticated):
            for msg in stream:
                got.append((msg.id, msg.event))
        self.assertEqual(got, [(None, "hello"), ("5.0", "order"), ("5.1", "fill"), (None, "hello"),
                               ("6.0", "ledger")])
        sent = [r[2].get("Last-Event-ID") for r in self.fake.requests]
        self.assertEqual(sent, [None, "5.1", "6.0"])
        self.assertEqual(stream.last_event_id, "6.0")

    def test_max_reconnects_counts_reconnects_without_a_message(self):
        # a stream that reconnects now and then but gets messages in between keeps going
        msg = self.sse([("1.0", "order", {"type": "order"})])
        self.fake.script = [msg, msg, msg, msg]
        got = []
        stream = self.client.stream(min_backoff=0.01, max_backoff=0.02, max_reconnects=1)
        for m in stream:
            got.append(m.id)
            if len(got) == 4:
                stream.close()
        self.assertEqual(got, ["1.0"] * 4)
        # without messages: the first connection and max_reconnects reconnects, then it stops
        self.fake.requests.clear()
        self.fake.script = [self.sse([])] * 5
        self.assertEqual(list(self.client.stream(min_backoff=0.01, max_backoff=0.02, max_reconnects=2)), [])
        self.assertEqual(len(self.fake.requests), 3)

    def test_no_reconnect_on_rate_limit(self):
        self.fake.script = [lambda h: h.reply(429, problem(429, "rate_limited"), {"Retry-After": "1"})]
        with self.assertRaises(RateLimited):
            list(self.client.stream(reconnect=False))
        self.assertEqual(len(self.fake.requests), 1)

    def test_close_from_another_thread(self):
        def slow(h):
            h.send_response(200)
            h.send_header("Content-Type", "text/event-stream")
            h.end_headers()
            h.wfile.write(b"event: hello\ndata: {}\n\n")
            h.wfile.flush()
            time.sleep(3)
        self.fake.script = [slow]
        stream = self.client.stream()
        it = iter(stream)
        self.assertEqual(next(it).event, "hello")
        threading.Timer(0.2, stream.close).start()
        t0 = time.time()
        self.assertEqual(list(it), [])
        self.assertLess(time.time() - t0, 2.5)


class SpecTest(unittest.TestCase):
    def test_client_paths_exist(self):
        """Every request the client makes is an operation of docs/openapi.yaml (models.PATHS is
        generated from it)."""
        import re
        fake = Fake()
        try:
            c = AgoraClient(fake.url, "agora_tok_x_y", world="sbx-x", timeout=2)
            page = {"items": [], "nextCursor": None}
            world = {"id": "sbx-x", "config": {"rules": {}}}
            calls = [
                c.health, c.me, c.worlds, c.get_world, lambda: c.advance_clock(60), c.companies,
                lambda: c.company("ACME"), lambda: c.book("ACME", 5), lambda: c.executions("ACME"),
                lambda: c.candles("ACME"), c.auctions, lambda: c.auction("auc_aaaaaaaa"), c.leaderboard,
                lambda: c.events(after_seq=1), lambda: c.found_company("Acme", "ACME"),
                lambda: c.snapshot(with_rules=False), c.orders,
                lambda: c.place_order("ACME", "buy", 1, limit_price=1000), lambda: c.order("ord_aaaaaaaa"),
                lambda: c.order_by_client_id("x-1"), lambda: c.cancel_order("ord_aaaaaaaa"), c.cancel_all,
                c.fills, c.ledger, c.bonds, lambda: c.buy_bond(1, 100000), lambda: c.redeem_bond("bnd_aaaaaaaa"),
                lambda: c.declare_dividend(1), lambda: c.issue_shares(1), lambda: c.retire_shares(1),
                lambda: c.liquidate("ACME"),
            ]
            fake.script = [lambda h: h.reply(200, world if h.path.endswith("/sbx-x") else page)] * len(calls)
            for call in calls:
                call()
            templates = [(m, re.compile("^/api/v1" + re.sub(r"\{[^}]+\}", "[^/]+", p) + "$"))
                         for p, ms in PATHS.items() for m in ms]
            for method, path, _, _ in fake.requests:
                path = path.split("?")[0]
                self.assertTrue(any(m == method and rx.match(path) for m, rx in templates),
                                f"{method} {path} is not an operation of docs/openapi.yaml")
            self.assertEqual(len(fake.requests), len(calls))
        finally:
            fake.close()


if __name__ == "__main__":
    unittest.main()
