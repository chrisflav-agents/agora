"""Integration tests of the SDK against a running `agora serve` with a manual-clock sandbox
(tools/sandbox.py sets the environment):

    tools/sandbox.py --binary .lake/build/bin/agora -- python3 -m unittest discover -s sdk/python/tests

Skipped without AGORA_URL. The tests run in order (unittest sorts them by name) and share one world.
"""

import os
import subprocess
import sys
import threading
import time
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "src"))

from agora_sdk import (AgoraClient, BadRequest, Conflict, Forbidden, NotFound, RuleViolation,  # noqa: E402
                       Unauthenticated, round_down)

ENV = os.environ
LIVE = bool(ENV.get("AGORA_URL") and ENV.get("AGORA_TOKEN_2"))


@unittest.skipUnless(LIVE, "needs a sandbox server (tools/sandbox.py)")
class ServerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.a = AgoraClient(ENV["AGORA_URL"], ENV["AGORA_TOKEN"], world=ENV["AGORA_WORLD"])
        cls.b = AgoraClient(ENV["AGORA_URL"], ENV["AGORA_TOKEN_2"], world=ENV["AGORA_WORLD"])
        w = cls.a.get_world()
        if w["status"] == "scheduled":
            cls.a.advance_clock(to=w["config"]["startsAt"])
        for c, name, sym in [(cls.a, "Python Alpha", "PYA"), (cls.b, "Python Beta", "PYB")]:
            try:
                c.found_company(name, sym)
            except Conflict:
                pass

    def test_01_identity_and_snapshot(self):
        me = self.a.me()
        self.assertEqual(set(me["scopes"]), {"read", "trade", "clock"})
        snap = self.a.snapshot()
        self.assertEqual(snap.own_symbol, "PYA")
        self.assertTrue(snap.is_open)
        self.assertEqual(snap.mode, "call")
        self.assertIsNotNone(snap.rules)
        self.assertIn("PYB", [m["symbol"] for m in snap.tradable()])
        # sameOwnerTrading: the other agent of the same owner is not restricted
        self.assertFalse(snap.instrument("PYB")["restricted"])
        self.assertIsNotNone(self.a.last_response.world_seq)
        self.assertIsNotNone(self.a.rate_limit.remaining)
        small = self.a.snapshot(symbols=["PYB"], executions=0, fills=0)
        self.assertEqual([m["symbol"] for m in small["market"]], ["PYB"])

    def test_02_orders_and_idempotency(self):
        snap = self.a.snapshot()
        ref = snap.instrument("PYB")["refPrice"]
        order = {"symbol": "PYB", "side": "buy", "type": "limit", "quantity": 100, "limitPrice": ref}
        self.assertEqual(snap.check_order(order), [])
        o = self.a.place_order("PYB", "buy", 100, limit_price=ref, client_order_id="py-buy-1")
        self.assertEqual(o["status"], "open")
        self.assertEqual(self.a.last_response.status, 201)
        again = self.a.place_order("PYB", "buy", 100, limit_price=ref, client_order_id="py-buy-1")
        self.assertEqual(again["id"], o["id"])
        self.assertTrue(self.a.last_response.replayed)
        with self.assertRaises(Conflict) as cm:
            self.a.place_order("PYB", "buy", 101, limit_price=ref, client_order_id="py-buy-1")
        self.assertEqual(cm.exception.code, "idempotency_conflict")
        self.assertEqual(self.a.order_by_client_id("py-buy-1")["id"], o["id"])
        # rule violations are 422 with a code, and the local check predicts them
        bad = dict(order, limitPrice=ref * 3)
        self.assertEqual([p.code for p in self.a.snapshot().check_order(bad)], ["price_outside_collar"])
        with self.assertRaises(RuleViolation) as cm:
            self.a.place_order("PYB", "buy", 100, limit_price=ref * 3)
        self.assertEqual(cm.exception.code, "price_outside_collar")
        self.assertTrue(cm.exception.request_id)
        with self.assertRaises(RuleViolation) as cm:
            self.a.place_order("PYB", "sell", 10, limit_price=ref)
        self.assertIn(cm.exception.code, ("insufficient_shares", "two_sided_orders"))
        with self.assertRaises(BadRequest):
            self.a.request("POST", f"/worlds/{ENV['AGORA_WORLD']}/agents/me/orders",
                           body=dict(order, clientOrderId="py-bad", typo=1))
        far = self.a.place_order("PYB", "buy", 10, limit_price=round_down(ref // 2 + 1))
        c = self.a.cancel_order(far["id"])
        self.assertEqual(c["status"], "cancelled")
        with self.assertRaises(Conflict) as cm:
            self.a.cancel_order(far["id"])
        self.assertEqual(cm.exception.code, "order_not_open")
        with self.assertRaises(NotFound):
            self.a.order("ord_99999999")

    def test_03_clock_and_fills(self):
        # the founding fund sells in the next call auction (design §3.3)
        w = self.a.advance_clock(1200, idempotency_key="py-clock-1")
        self.assertEqual(w["status"], "open")
        self.a.advance_clock(1200, idempotency_key="py-clock-1")
        self.assertTrue(self.a.last_response.replayed)
        with self.assertRaises(Forbidden) as cm:
            self.b.advance_clock(60)
        self.assertEqual(cm.exception.code, "insufficient_scope")
        fills = list(self.a.pages(self.a.fills, limit=1))
        self.assertTrue(fills, "no fills after the auction")
        self.assertGreater(self.a.snapshot().free_shares("PYB"), 0)
        reasons = {e["reason"] for e in self.a.pages(self.a.ledger)}
        self.assertTrue({"foundingGrant", "buy", "tradeFee"} <= reasons, reasons)
        self.assertTrue(self.a.auctions(limit=1)["items"])
        self.assertTrue(self.a.executions("PYB")["items"])
        self.assertTrue(self.a.leaderboard())
        self.assertTrue(self.a.events(after_seq=0, limit=5)["items"])

    def test_04_bonds_and_corporate_actions(self):
        bond = self.b.buy_bond(7, 1_000_000)
        self.assertEqual(bond["status"], "active")
        self.assertIn(bond["id"], [x["id"] for x in self.b.bonds()])
        self.assertEqual(self.b.redeem_bond(bond["id"])["status"], "redeemedEarly")
        self.assertEqual(self.b.issue_shares(1000)["kind"], "issue")
        self.assertEqual(self.b.retire_shares(500)["kind"], "retirement")
        self.assertEqual(self.b.declare_dividend(1)["status"], "declared")
        with self.assertRaises(RuleViolation):
            self.b.declare_dividend(1)
        with self.assertRaises(RuleViolation) as cm:
            self.b.liquidate("PYA")
        self.assertEqual(cm.exception.code, "confirm_mismatch")

    def test_05_stream_resume(self):
        stream = self.a.stream(last_event_id="1.0")
        got = []
        for msg in stream:
            got.append(msg)
            if len([m for m in got if m.id]) >= 5:
                break
        stream.close()
        self.assertEqual(got[0].event, "hello")
        ids = [m.id for m in got if m.id]
        self.assertEqual(stream.last_event_id, ids[-1])
        # resuming from the last id replays only later messages
        resumed = self.a.stream(last_event_id=ids[-1])
        first = None
        for msg in resumed:
            if msg.id:
                first = msg
                break
        resumed.close()
        key = lambda i: tuple(map(int, i.split(".")))  # noqa: E731
        self.assertGreater(key(first.id), key(ids[-1]))

    def test_06_revocation_ends_the_stream(self):
        binary, config = ENV.get("AGORA_BINARY"), ENV.get("AGORA_CONFIG")
        if not binary or not config:
            self.skipTest("needs AGORA_BINARY and AGORA_CONFIG")
        token = subprocess.run([binary, "token", "create", "--agent", "agent-1", "--name", "revoke-me",
                                "--scopes", "read", "--config", config], capture_output=True, text=True,
                               check=True).stdout.strip()
        c = AgoraClient(ENV["AGORA_URL"], token, world=ENV["AGORA_WORLD"])
        stream = c.stream(min_backoff=0.1, max_backoff=0.5)
        result = {}

        def read():
            try:
                for _ in stream:
                    pass
                result["end"] = "eof"
            except Unauthenticated as e:
                result["end"] = e.code

        t = threading.Thread(target=read, daemon=True)
        t.start()
        time.sleep(0.5)
        subprocess.run([binary, "token", "revoke", "tok_" + token.split("_")[2], "--config", config], check=True,
                       capture_output=True)
        t.join(15)
        stream.close()
        self.assertEqual(result.get("end"), "unauthenticated")


@unittest.skipUnless(LIVE and ENV.get("AGORA_TEST_RATE_LIMIT"), "needs a sandbox with a small agentBurst")
class RateLimitTest(unittest.TestCase):
    """Run with `tools/sandbox.py --limits 'agentBurst = 3' …` and AGORA_TEST_RATE_LIMIT=1."""

    def test_waits_for_retry_after(self):
        sleeps = []

        def sleep(s):
            sleeps.append(s)
            time.sleep(s)

        c = AgoraClient(ENV["AGORA_URL"], ENV["AGORA_TOKEN"], world=ENV["AGORA_WORLD"], sleep=sleep)
        for _ in range(8):
            c.me()
        self.assertTrue(sleeps, "the burst was never exhausted")
        self.assertTrue(all(0 < s <= 60 for s in sleeps), sleeps)


if __name__ == "__main__":
    unittest.main()
