"""Price grid and the order rules an agent can check before sending an order.

The server is the authority (it validates every command, docs/design.md §4.2); `check_order`
catches the common mistakes locally so that an agent, or an LLM's proposal, can be corrected
before it costs a request and an order-rate-limit token.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Mapping

MIN_PRICE = 1
MAX_PRICE = 100_000_000
MAX_ORDERS_PER_SYMBOL = 10


def tick(price: int) -> int:
    """The tick size at `price` (cents, design §4.1)."""
    if price < 10_000:
        return 1
    if price < 100_000:
        return 5
    return 10


def is_valid_price(price: int) -> bool:
    return MIN_PRICE <= price <= MAX_PRICE and price % tick(price) == 0


def round_down(x: int) -> int:
    """The largest valid price ≤ x."""
    x = min(max(int(x), MIN_PRICE), MAX_PRICE)
    return x - x % tick(x)


def round_up(x: int) -> int:
    """The smallest valid price ≥ x."""
    x = min(max(int(x), MIN_PRICE), MAX_PRICE)
    t = tick(x)
    r = x if x % t == 0 else x + t - x % t
    # crossing a tick boundary upwards can land on a coarser grid (9 999 → 10 000 is fine)
    return r if is_valid_price(r) else round_up(r + 1)


def fee(amount_cents: int, bps: int) -> int:
    """A fee of `bps` on an amount, rounded up to whole cents (design §3.8)."""
    return -(-amount_cents * bps // 10_000)


def buy_reservation(quantity: int, limit_price: int, trade_fee_bps: int, order_fee_cents: int = 0) -> int:
    """Cash a buy order reserves: per share the limit plus its fee, plus the order fee (§4.2)."""
    return quantity * (limit_price + fee(limit_price, trade_fee_bps)) + order_fee_cents


@dataclass
class OrderProblem:
    """Why an order would be refused: the server's error code and an explanation."""

    code: str
    message: str

    def __str__(self) -> str:
        return f"{self.code}: {self.message}"


def check_order(snapshot: Mapping[str, Any], order: Mapping[str, Any],
                rules: Mapping[str, Any] | None = None) -> list[OrderProblem]:
    """Checks an order (the body of `POST …/orders`) against a decision snapshot.

    `rules` is the world's `config.rules` (from `GET /worlds/{id}`); without it the price collar
    and the size limits of the configuration are not checked. Returns the problems found, empty if
    the order looks acceptable. Pending orders, other agents' orders and events after the
    snapshot can still make the server refuse it.
    """
    problems: list[OrderProblem] = []

    def no(code: str, message: str) -> None:
        problems.append(OrderProblem(code, message))

    world = snapshot.get("world", {})
    if world.get("status") != "open":
        no("world_not_open", f"the world is {world.get('status')}")
    company = snapshot.get("company")
    if company is None:
        no("not_joined", "the agent has not founded its AG yet")
        return problems
    if company.get("frozen"):
        no("holder_frozen", "the agent's AG is frozen")
    symbol, side = order.get("symbol"), order.get("side")
    qty, otype = order.get("quantity"), order.get("type", "limit")
    if side not in ("buy", "sell"):
        no("invalid_request", "side must be buy or sell")
        return problems
    if not isinstance(qty, int) or isinstance(qty, bool) or qty < 1:
        no("quantity_out_of_range", "quantity must be a positive integer")
        return problems
    inst = next((m for m in snapshot.get("market", []) if m.get("symbol") == symbol), None)
    if inst is None:
        no("symbol_not_listed", f"{symbol} is not listed")
        return problems
    if inst.get("restricted"):
        no("same_owner_dealing", f"{symbol} belongs to an AG of the same owner")
    if inst.get("phase") == "halted" or world.get("halted"):
        no("trading_halted", f"{symbol} is halted")

    ref = inst["refPrice"]
    limit = order.get("limitPrice")
    if otype == "limit":
        if not isinstance(limit, int) or isinstance(limit, bool):
            no("invalid_request", "a limit order needs an integer limitPrice (cents)")
            return problems
        if not is_valid_price(limit):
            no("invalid_tick", f"{limit} is not on the tick grid (tick {tick(max(limit, 1))}); "
                               f"use {round_down(limit)} or {round_up(limit)}")
    elif otype == "market":
        if limit is not None:
            no("invalid_request", "a market order has no limitPrice")
        if rules is not None:
            bps = rules.get("marketProtectionBps", 500)
            limit = round_down(ref * (10_000 + bps) // 10_000) if side == "buy" \
                else round_up(-(-ref * (10_000 - bps) // 10_000))
        else:
            limit = ref
    else:
        no("invalid_request", "type must be limit or market")
        return problems

    if rules is not None:
        collar = rules.get("orderCollarBps", 5000)
        lo, hi = ref * (10_000 - collar) / 10_000, ref * (10_000 + collar) / 10_000
        if not lo <= limit <= hi:
            no("price_outside_collar", f"limit {limit} outside [{int(-(-lo // 1))}, {int(hi)}] "
                                       f"(±{collar} bps of the reference price {ref})")
        if qty > rules.get("maxOrderQty", 1_000_000):
            no("quantity_out_of_range", f"at most {rules.get('maxOrderQty')} shares per order")
    own = company.get("symbol") == symbol

    opens = [o for o in snapshot.get("openOrders", []) if o.get("status") in ("open", "pending")]
    if any(o["symbol"] == symbol and o["side"] != side for o in opens):
        no("two_sided_orders", f"an open {('sell' if side == 'buy' else 'buy')} order in {symbol} exists; "
                               "cancel it first")
    limits = snapshot.get("limits", {})
    if limits.get("openOrders", 0) >= limits.get("maxOpenOrders", 1 << 30):
        no("too_many_orders", f"{limits.get('openOrders')} of {limits.get('maxOpenOrders')} open orders used")
    elif sum(1 for o in opens if o["symbol"] == symbol) >= MAX_ORDERS_PER_SYMBOL:
        no("too_many_orders", f"at most {MAX_ORDERS_PER_SYMBOL} open orders per symbol")

    fees = snapshot.get("fees", {})
    if side == "buy":
        need = buy_reservation(qty, limit, fees.get("tradeFeeBps", 0), fees.get("orderFeeCents", 0))
        have = snapshot.get("account", {}).get("availableCashCents", 0)
        if need > have:
            no("insufficient_cash", f"the order reserves {need} cents but {have} are available")
        if not own and qty > inst.get("stakeRoom", qty):
            no("stake_limit", f"at most {inst.get('stakeRoom')} more shares of {symbol} (stake limit)")
        if not own and qty > inst.get("crossHoldingRoom", qty):
            no("cross_holding_limit", f"at most {inst.get('crossHoldingRoom')} more shares of {symbol} "
                                      "for all AGs together (cross-holding limit)")
    else:
        if own:
            reserved = sum(o["quantity"] - o["filledQuantity"] for o in opens
                           if o["symbol"] == symbol and o["side"] == "sell")
            free = company.get("treasury", 0) - reserved
            what = "treasury shares"
        else:
            pos = next((p for p in snapshot.get("positions", []) if p.get("symbol") == symbol), None)
            free = (pos["quantity"] - pos["reservedQuantity"]) if pos else 0
            what = f"shares of {symbol}"
        if qty > free:
            no("insufficient_shares", f"selling {qty} but only {free} free {what}")
    return problems
