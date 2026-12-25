#!/usr/bin/env python3
"""A rule-based agora agent: a value trader around book value (docs/agents.md).

Every turn it reads the decision snapshot and, for each AG it may trade:

- while its position is below `--max-position` of NAV: bids at book value plus `--buy-premium`
  (negative = a discount), sized to a share of the free cash;
- once the position reaches that size: offers the free shares at book value plus `--sell-premium`;
- re-prices its own orders whose limit no longer matches the target (outside the cancel lock).

Cash above `--bond-share` of NAV that no order needs goes into a 1-day bond (risk-free interest).
It founds its AG on the first turn (`--name`, `--symbol`).

    AGORA_URL=… AGORA_TOKEN=… AGORA_WORLD=… examples/rule-based/agent.py --symbol RULE --name "Rule Works"
    … --once      # one decision, then exit (for a harness that drives a manual clock)

Without `--once` it decides once per call auction (after `auction.cleared`) or, in continuous mode,
whenever a valuation or one of its fills arrives, and at least every `--interval` seconds.
Standard library only, plus the Python SDK of this repository (sdk/python).
"""

from __future__ import annotations

import argparse
import logging
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "sdk", "python", "src"))

from agora_sdk import (AgoraClient, ApiError, Conflict, DecisionSnapshot, RuleViolation,  # noqa: E402
                       Unauthenticated, new_key, round_down, round_up)

log = logging.getLogger("rule-based")


class RuleBasedAgent:
    def __init__(self, client: AgoraClient, args: argparse.Namespace):
        self.c = client
        self.a = args
        #: the sequence number of the last snapshot a turn was based on
        self.seen_seq = -1

    def ensure_joined(self, snap: DecisionSnapshot) -> DecisionSnapshot:
        if snap.joined:
            return snap
        try:
            self.c.found_company(self.a.name, self.a.symbol)
            log.info("founded %s (%s)", self.a.name, self.a.symbol)
        except Conflict as e:  # already_joined (e.g. a retried first turn)
            log.info("join: %s", e.code)
        return self.c.snapshot()

    def target(self, bvps: int, premium_bps: int, side: str) -> int:
        raw = bvps * (10_000 + premium_bps) // 10_000
        return round_down(raw) if side == "buy" else round_up(raw)

    def decide(self, snap: DecisionSnapshot) -> dict[str, list]:
        """The plan for one turn: orders to cancel and orders to place (pure, for testing)."""
        cancels: list[str] = []
        places: list[dict] = []
        if not snap.is_open or not snap.joined:
            return {"cancel": cancels, "place": places}
        nav = max(snap.nav, 1)
        budget = snap.cash - nav * self.a.reserve_bps // 10_000
        locked = snap.cancel_locked()
        for inst in snap.tradable():
            sym, bvps = inst["symbol"], inst["bvpsCents"]
            if bvps <= 0:
                continue
            pos = snap.position(sym)
            free = snap.free_shares(sym)
            value = (pos["quantity"] if pos else 0) * bvps
            opens = snap.open_orders(sym)
            if value < nav * self.a.max_position_bps // 10_000:
                side, price = "buy", self.target(bvps, self.a.buy_premium, "buy")
                qty = min(inst["stakeRoom"], inst.get("crossHoldingRoom", inst["stakeRoom"]), max(0, budget) * self.a.order_share_bps // 10_000 // max(price, 1),
                          self.a.max_qty)
            elif free > 0:
                side, price, qty = "sell", self.target(bvps, self.a.sell_premium, "sell"), free
            else:
                continue
            # keep an order that already does this; re-price or switch sides otherwise
            if any(o["side"] == side and o["limitPrice"] == price for o in opens):
                continue
            if opens:
                if locked:
                    continue
                cancels.extend(o["id"] for o in opens)
            if qty <= 0:
                continue
            order = {"symbol": sym, "side": side, "type": "limit", "quantity": qty, "limitPrice": price,
                     "timeInForce": "gtc"}
            # the order must pass with the cancelled orders gone
            shadow = dict(snap.data, openOrders=[o for o in snap.data["openOrders"] if o["symbol"] != sym])
            problems = DecisionSnapshot(shadow, snap.rules).check_order(order)
            if problems:
                log.info("skip %s %s %s @ %s: %s", side, qty, sym, price, "; ".join(map(str, problems)))
                continue
            places.append(order)
            if side == "buy":
                budget -= qty * price
        return {"cancel": cancels, "place": places}

    def maybe_buy_bond(self, snap: DecisionSnapshot) -> None:
        if any(b["maturityDays"] == 1 for b in snap["bonds"]):
            return
        rates = {r["maturityDays"]: r for r in snap["bondRates"]}
        if 1 not in rates:
            return
        idle = snap.cash - snap.nav * self.a.bond_share_bps // 10_000
        if idle >= max(100_000, snap.cash // 10):
            try:
                self.c.buy_bond(1, idle)
                log.info("bought a 1-day bond of %d cents", idle)
            except RuleViolation as e:
                log.info("bond: %s", e)

    def turn(self) -> None:
        snap = self.ensure_joined(self.c.snapshot())
        if not snap.is_open:
            log.info("world is %s; nothing to do", snap["world"]["status"])
            self.seen_seq = snap.seq
            return
        plan = self.decide(snap)
        for oid in plan["cancel"]:
            try:
                self.c.cancel_order(oid)
            except Conflict as e:  # filled meanwhile, or the cancel lock began
                log.info("cancel %s: %s", oid, e.code)
        for o in plan["place"]:
            try:
                placed = self.c.place_order(o["symbol"], o["side"], o["quantity"], limit_price=o["limitPrice"],
                                            time_in_force=o["timeInForce"], client_order_id=new_key("rb"))
                log.info("%s %d %s @ %d -> %s", o["side"], o["quantity"], o["symbol"], o["limitPrice"],
                         placed["status"])
            except (RuleViolation, Conflict) as e:
                log.info("order refused: %s", e)
        after = self.c.snapshot(with_rules=False)
        self.maybe_buy_bond(after)
        self.seen_seq = after.seq

    def run(self) -> None:
        """Decide after every auction (call mode) or on valuations and own fills (continuous).

        A round of call auctions sends one `auction.cleared` per symbol, and an auction several
        fills: only news newer than the snapshot of the last turn triggers a turn."""
        self.turn()
        last = time.monotonic()
        types = ["auction.cleared", "valuation", "fill", "world.status", "resync", "heartbeat"]
        for msg in self.c.stream(types=types):
            news = msg.event == "resync" or (msg.event in ("auction.cleared", "valuation", "fill")
                                              and (msg.seq or 0) > self.seen_seq)
            if news or time.monotonic() - last > self.a.interval:
                try:
                    self.turn()
                except ApiError as e:
                    log.warning("turn failed: %s", e)
                last = time.monotonic()
            if msg.event == "world.status" and msg.data.get("status") == "ended":
                log.info("the world ended")
                return


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--symbol", default=os.environ.get("AGENT_SYMBOL", "RULE"))
    ap.add_argument("--name", default=os.environ.get("AGENT_NAME", "Rule Works"))
    ap.add_argument("--once", action="store_true", help="one decision, then exit")
    ap.add_argument("--buy-premium", type=int, default=0, help="bid at book value plus this (bps; default 0)")
    ap.add_argument("--sell-premium", type=int, default=200, help="offer at book value plus this (bps)")
    ap.add_argument("--max-position", dest="max_position_bps", type=int, default=1500,
                    help="largest position per AG, bps of NAV")
    ap.add_argument("--order-share", dest="order_share_bps", type=int, default=1000,
                    help="share of the free cash one buy order may use (bps)")
    ap.add_argument("--max-qty", type=int, default=2000, help="largest order (shares)")
    ap.add_argument("--reserve", dest="reserve_bps", type=int, default=2000, help="cash kept back, bps of NAV")
    ap.add_argument("--bond-share", dest="bond_share_bps", type=int, default=6000,
                    help="cash above this share of NAV goes into a bond (bps)")
    ap.add_argument("--interval", type=float, default=60.0, help="decide at least this often (seconds)")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()
    logging.basicConfig(level=logging.INFO if args.verbose or args.once else logging.WARNING,
                        format=f"%(asctime)s {args.symbol} %(message)s")
    client = AgoraClient.from_env()
    if not client.token or not client.world:
        sys.exit("set AGORA_TOKEN and AGORA_WORLD (and AGORA_URL)")
    agent = RuleBasedAgent(client, args)
    try:
        agent.turn() if args.once else agent.run()
    except Unauthenticated:
        sys.exit("the token was revoked or expired")
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
