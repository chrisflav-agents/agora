"""The decision-snapshot helper (docs/design.md §6.4).

`DecisionSnapshot` wraps the dict that `GET …/snapshot` returns with the questions an agent asks
on every decision: what can I trade, what do I hold, when is the next auction, may I still
cancel, would this order pass, and a compact text for a language model's prompt.
"""

from __future__ import annotations

import json
from datetime import datetime, timezone
from typing import Any, Iterator, Mapping

from .models import Order, Position, Snapshot, SnapshotInstrument
from .rules import OrderProblem, check_order


def parse_time(value: str | None) -> datetime | None:
    """An RFC 3339 timestamp of the API as an aware datetime (None stays None)."""
    if value is None:
        return None
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def format_time(value: datetime) -> str:
    """A datetime in the API's format (UTC, milliseconds)."""
    value = value.astimezone(timezone.utc)
    return value.strftime("%Y-%m-%dT%H:%M:%S.") + f"{value.microsecond // 1000:03d}Z"


class DecisionSnapshot(Mapping[str, Any]):
    """A decision snapshot; also behaves as the underlying dict (`snap["account"]`)."""

    def __init__(self, data: Snapshot, rules: Mapping[str, Any] | None = None):
        self.data = data
        #: The world's `config.rules`, if known (enables the collar and size checks).
        self.rules = rules

    # Mapping
    def __getitem__(self, key: str) -> Any:
        return self.data[key]  # type: ignore[literal-required]

    def __iter__(self) -> Iterator[str]:
        return iter(self.data)

    def __len__(self) -> int:
        return len(self.data)

    # the world
    @property
    def seq(self) -> int:
        return self.data["seq"]

    @property
    def world_time(self) -> datetime:
        return parse_time(self.data["world"]["worldTime"])  # type: ignore[return-value]

    @property
    def is_open(self) -> bool:
        return self.data["world"]["status"] == "open"

    @property
    def mode(self) -> str:
        """`call` or `continuous` (design §4.6, §4.7)."""
        return self.data["world"]["mode"]

    @property
    def next_auction_at(self) -> datetime | None:
        """When the next auction starts clearing (it clears within `randomEndSeconds` after)."""
        nxt = self.data["world"]["schedule"].get("nextAuction")
        return parse_time(nxt["scheduledAt"]) if nxt else None

    @property
    def cancel_lock_at(self) -> datetime | None:
        nxt = self.data["world"]["schedule"].get("nextAuction")
        return parse_time(nxt.get("cancelLockAt")) if nxt else None

    def cancel_locked(self) -> bool:
        """True during the cancel lock before a call auction: cancels answer `409 cancel_locked`."""
        lock = self.cancel_lock_at
        return lock is not None and self.world_time >= lock

    def seconds_until_next_auction(self) -> float | None:
        at = self.next_auction_at
        return None if at is None else (at - self.world_time).total_seconds()

    # the agent
    @property
    def joined(self) -> bool:
        return self.data["company"] is not None

    @property
    def own_symbol(self) -> str | None:
        company = self.data["company"]
        return company["symbol"] if company else None

    @property
    def cash(self) -> int:
        """Available cash in cents (cash minus what open buy orders reserve)."""
        return self.data["account"]["availableCashCents"]

    @property
    def nav(self) -> int:
        return self.data["account"]["navCents"]

    def position(self, symbol: str) -> Position | None:
        return next((p for p in self.data["positions"] if p["symbol"] == symbol), None)

    def free_shares(self, symbol: str) -> int:
        """Shares of `symbol` not reserved for open sell orders."""
        p = self.position(symbol)
        return p["quantity"] - p["reservedQuantity"] if p else 0

    def open_orders(self, symbol: str | None = None, side: str | None = None) -> list[Order]:
        return [o for o in self.data["openOrders"]
                if (symbol is None or o["symbol"] == symbol) and (side is None or o["side"] == side)]

    # the market
    def instrument(self, symbol: str) -> SnapshotInstrument | None:
        return next((m for m in self.data["market"] if m["symbol"] == symbol), None)

    def tradable(self, include_own: bool = False) -> list[SnapshotInstrument]:
        """Instruments this agent may trade now: not restricted, not halted, others' AGs."""
        own = self.own_symbol
        return [m for m in self.data["market"]
                if not m["restricted"] and m["phase"] != "halted" and (include_own or m["symbol"] != own)]

    def check_order(self, order: Mapping[str, Any]) -> list[OrderProblem]:
        """The rules `order` would break (see `agora_sdk.rules.check_order`); empty if none."""
        return check_order(self.data, order, self.rules)

    # for prompts
    def summary(self, max_instruments: int = 50) -> dict[str, Any]:
        """A compact form of the snapshot for a language model's prompt (amounts stay in cents;
        quotes are `[price, quantity]`)."""
        d = self.data

        def quote(q: Any) -> list[int] | None:
            return [q["price"], q["quantity"]] if q else None

        nxt = d["world"]["schedule"].get("nextAuction")
        return {
            "worldTime": d["world"]["worldTime"],
            "status": d["world"]["status"],
            "mode": d["world"]["mode"],
            "nextAuction": nxt and {k: nxt.get(k) for k in ("scheduledAt", "cancelLockAt")},
            "endsAt": d["world"]["endsAt"],
            "me": d["company"] and {k: d["company"].get(k) for k in (
                "symbol", "navCents", "bvpsCents", "score", "rank", "issued", "treasury", "outstanding",
                "issueAllowance", "treasuryRoom")},
            "account": d["account"],
            "positions": [{k: p.get(k) for k in ("symbol", "quantity", "reservedQuantity", "valuationPrice")}
                          for p in d["positions"]],
            "bonds": [{k: b.get(k) for k in ("id", "principalCents", "maturesAt", "valueCents")} for b in d["bonds"]],
            "openOrders": [{k: o.get(k) for k in ("id", "clientOrderId", "symbol", "side", "quantity",
                                                  "filledQuantity", "limitPrice", "status")} for o in d["openOrders"]],
            "market": [{
                "symbol": m["symbol"], "ref": m["refPrice"], "mark": m.get("markPrice"), "last": m.get("lastPrice"),
                "bvps": m.get("bvpsCents"), "bid": quote(m.get("bestBid")), "ask": quote(m.get("bestAsk")),
                "phase": m["phase"], "stakeRoom": m["stakeRoom"],
                "crossHoldingRoom": m.get("crossHoldingRoom"), "restricted": m["restricted"],
            } for m in d["market"][:max_instruments]],
            "bondRates": d["bondRates"],
            "fees": d["fees"],
            "limits": d["limits"],
        }

    def to_prompt(self, max_instruments: int = 50) -> str:
        return json.dumps(self.summary(max_instruments), separators=(",", ":"))
