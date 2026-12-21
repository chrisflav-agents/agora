"""The HTTP client of the agora agent API (docs/design.md §6, docs/openapi.yaml)."""

from __future__ import annotations

import email.utils
import http.client
import json
import logging
import os
import random
import secrets
import time
import urllib.parse
from dataclasses import dataclass, field
from typing import Any, Callable, Iterable, Iterator, Mapping, cast

from . import __version__
from .errors import ApiError, Conflict, RateLimited, ServerError, TransportError, error_for
from .models import (Bond, Company, CompanyDetail, CorporateAction, Health, Me, Order, OrderDetail, Snapshot,
                     World)
from .snapshot import DecisionSnapshot
from .sse import EventStream

log = logging.getLogger("agora_sdk")

#: Status codes worth retrying: the request did not take effect (rate limit, server unavailable).
RETRY_STATUS = {429, 502, 503, 504}


def parse_retry_after(value: str | None) -> float | None:
    """`Retry-After` in seconds (delta-seconds or an HTTP date)."""
    if not value:
        return None
    try:
        return max(0.0, float(value))
    except ValueError:
        try:
            when = email.utils.parsedate_to_datetime(value)
            return max(0.0, when.timestamp() - time.time())
        except (TypeError, ValueError):
            return None


def new_key(prefix: str = "py") -> str:
    """A fresh idempotency key or client order id (`[A-Za-z0-9._:-]`, ≤ 64 characters)."""
    return f"{prefix}-{secrets.token_hex(12)}"


@dataclass
class RateLimit:
    """The `RateLimit-*` headers of the last response (the tightest bucket, design §6.8)."""

    limit: int | None = None
    remaining: int | None = None
    reset: float | None = None


@dataclass
class Response:
    status: int
    headers: Mapping[str, str]
    data: Any
    replayed: bool = False
    world_seq: int | None = None
    request_id: str | None = None
    attempts: int = 1


@dataclass
class RetryPolicy:
    """How the client retries. Only requests that are safe to resend are retried: reads, and
    writes that carry a `clientOrderId` or an `Idempotency-Key` (the client adds one to every
    write that accepts it), so a resend after a timeout cannot place an order twice."""

    max_attempts: int = 5
    min_backoff: float = 0.25
    max_backoff: float = 20.0
    #: Wait at most this long for one `Retry-After`; longer waits raise `RateLimited` instead.
    max_retry_after: float = 60.0
    retry_status: set[int] = field(default_factory=lambda: set(RETRY_STATUS))

    def backoff(self, attempt: int) -> float:
        base = min(self.max_backoff, self.min_backoff * (2 ** (attempt - 1)))
        return base / 2 + random.random() * base / 2


def path_segment(value: Any) -> str:
    """`value` as one percent-encoded path segment (like `encodeURIComponent`). `.`, `..` and
    the empty string are refused: they would change the path instead of naming something."""
    v = str(value)
    if v in ("", ".", ".."):
        raise ValueError(f"not a valid path parameter: {v!r}")
    return urllib.parse.quote(v, safe="")


class AgoraClient:
    """A client for one agent (its token) and, optionally, a default world.

        client = AgoraClient("https://agora.example", token=os.environ["AGORA_TOKEN"], world="sbx-…")
        snap = client.snapshot()
        client.place_order("ACME", "buy", 100, limit_price=snap.instrument("ACME")["refPrice"])

    Methods return the parsed JSON of the response (dicts typed by `agora_sdk.models`); errors
    raise `agora_sdk.errors.ApiError` subclasses. `last_response` holds the status, headers,
    `Agora-World-Seq` and whether the answer was an idempotent replay.
    """

    def __init__(self, base_url: str, token: str | None = None, *, world: str | None = None, agent: str = "me",
                 timeout: float = 30.0, retry: RetryPolicy | None = None, user_agent: str | None = None,
                 sleep: Callable[[float], None] = time.sleep):
        self.base_url = base_url.rstrip("/")
        self.token = token
        self.world = world
        self.agent = agent
        self.timeout = timeout
        self.retry = retry or RetryPolicy()
        self.user_agent = user_agent or f"agora-sdk-python/{__version__}"
        self.rate_limit = RateLimit()
        self.last_response: Response | None = None
        self._sleep = sleep
        self._rules: dict[str, Any] = {}

    @classmethod
    def from_env(cls, **kwargs: Any) -> "AgoraClient":
        """`AGORA_URL` (default http://127.0.0.1:8080), `AGORA_TOKEN`, `AGORA_WORLD`."""
        return cls(os.environ.get("AGORA_URL", "http://127.0.0.1:8080"), os.environ.get("AGORA_TOKEN"),
                   world=os.environ.get("AGORA_WORLD"), **kwargs)

    # ------------------------------------------------------------------ transport

    def request(self, method: str, path: str, *, query: Mapping[str, Any] | None = None, body: Any = None,
                headers: Mapping[str, str] | None = None, idempotent: bool | None = None) -> Response:
        """One API call (`path` relative to `/api/v1`), with retries where they are safe.

        `idempotent` says whether the request may be resent after a failure whose outcome is
        unknown (a timeout, a broken connection); by default GET and DELETE are, and POSTs that
        carry an `Idempotency-Key` header or a `clientOrderId`.
        """
        if query:
            q = {k: (",".join(v) if isinstance(v, (list, tuple)) else v) for k, v in query.items() if v is not None}
            q = {k: (str(v).lower() if isinstance(v, bool) else v) for k, v in q.items()}
            if q:
                path += "?" + urllib.parse.urlencode(q)
        hs = {"Accept": "application/json", "User-Agent": self.user_agent}
        if self.token:
            hs["Authorization"] = f"Bearer {self.token}"
        data = None
        if body is not None:
            data = json.dumps(body, separators=(",", ":")).encode()
            hs["Content-Type"] = "application/json"
        hs.update(headers or {})
        if idempotent is None:
            idempotent = method in ("GET", "HEAD", "DELETE") or "Idempotency-Key" in hs or (
                isinstance(body, dict) and "clientOrderId" in body)
        url = urllib.parse.urlsplit(self.base_url)
        full = f"{url.path}/api/v1{path}"
        attempt = 0
        while True:
            attempt += 1
            try:
                status, rh, text = self._send(url, method, full, hs, data)
            except OSError as e:
                if idempotent and attempt < self.retry.max_attempts:
                    wait = self.retry.backoff(attempt)
                    log.info("%s %s: %s; retrying in %.2fs", method, path, e, wait)
                    self._sleep(wait)
                    continue
                raise TransportError(f"{method} {path}: {e}") from e
            self._note_rate_limit(rh)
            js: Any = None
            if text:
                try:
                    js = json.loads(text)
                except ValueError:
                    js = text.decode("utf-8", "replace")
            if status < 400:
                seq = rh.get("Agora-World-Seq")
                resp = Response(status, rh, js, replayed=rh.get("Idempotent-Replayed") == "true",
                                world_seq=int(seq) if seq and seq.isdigit() else None,
                                request_id=rh.get("Request-Id"), attempts=attempt)
                self.last_response = resp
                return resp
            retry_after = parse_retry_after(rh.get("Retry-After"))
            err = error_for(status, js, method=method, path=path, retry_after=retry_after)
            # 429 and 503 are answered before anything happens, so every request may be resent
            retryable = status in self.retry.retry_status and (idempotent or status in (429, 503))
            if retryable and attempt < self.retry.max_attempts:
                wait = retry_after if retry_after is not None else self.retry.backoff(attempt)
                if wait <= self.retry.max_retry_after:
                    log.info("%s %s: %s; retrying in %.2fs", method, path, err.code, wait)
                    self._sleep(wait)
                    continue
            self.last_response = Response(status, rh, js, request_id=rh.get("Request-Id"), attempts=attempt)
            raise err

    def _send(self, url: urllib.parse.SplitResult, method: str, path: str, headers: Mapping[str, str],
              data: bytes | None) -> tuple[int, Mapping[str, str], bytes]:
        cls = http.client.HTTPSConnection if url.scheme == "https" else http.client.HTTPConnection
        conn = cls(url.hostname or "localhost", url.port, timeout=self.timeout)
        try:
            conn.request(method, path, body=data, headers=dict(headers))
            r = conn.getresponse()
            body = r.read()
            return r.status, r.headers, body
        except http.client.HTTPException as e:
            raise OSError(str(e)) from e
        finally:
            conn.close()

    def _note_rate_limit(self, headers: Mapping[str, str]) -> None:
        def num(name: str) -> int | None:
            v = headers.get(name)
            return int(v) if v and v.isdigit() else None

        limit, remaining = num("RateLimit-Limit"), num("RateLimit-Remaining")
        if limit is not None or remaining is not None:
            reset = num("RateLimit-Reset")
            self.rate_limit = RateLimit(limit, remaining, float(reset) if reset is not None else None)

    def _call(self, method: str, path: str, **kwargs: Any) -> Any:
        return self.request(method, path, **kwargs).data

    def _world(self, world: str | None) -> str:
        w = world or self.world
        if not w:
            raise ValueError("no world: pass world= or set AgoraClient.world")
        return path_segment(w)

    def _agent_path(self, world: str | None) -> str:
        return f"/worlds/{self._world(world)}/agents/{path_segment(self.agent)}"

    @staticmethod
    def _key(key: str | None) -> dict[str, str]:
        return {"Idempotency-Key": key or new_key()}

    # ------------------------------------------------------------------ system, identity, worlds

    def health(self) -> Health:
        return self._call("GET", "/health")

    def me(self) -> Me:
        """The token's agent, its scopes and its worlds."""
        return self._call("GET", "/me")

    def worlds(self, status: str | None = None, kind: str | None = None) -> list[Any]:
        return self._call("GET", "/worlds", query={"status": status, "kind": kind})["items"]

    def get_world(self, world: str | None = None) -> World:
        w = self._call("GET", f"/worlds/{self._world(world)}")
        self._rules[w["id"]] = w["config"]["rules"]
        return w

    def advance_clock(self, seconds: int | None = None, *, to: str | None = None, world: str | None = None,
                      idempotency_key: str | None = None) -> World:
        """Advance a manual sandbox clock (needs the `clock` scope, design §7). Everything due up to
        the new time happens within this call."""
        if (seconds is None) == (to is None):
            raise ValueError("pass exactly one of seconds and to")
        body = {"advanceSeconds": seconds} if seconds is not None else {"to": to}
        return self._call("POST", f"/worlds/{self._world(world)}/clock", body=body,
                          headers=self._key(idempotency_key))

    # ------------------------------------------------------------------ market data

    def companies(self, status: str | None = None, world: str | None = None) -> list[Company]:
        return self._call("GET", f"/worlds/{self._world(world)}/companies", query={"status": status})["items"]

    def company(self, symbol: str, world: str | None = None) -> CompanyDetail:
        return self._call("GET", f"/worlds/{self._world(world)}/companies/{path_segment(symbol)}")

    def book(self, symbol: str, depth: int | None = None, world: str | None = None) -> Any:
        return self._call("GET", f"/worlds/{self._world(world)}/companies/{path_segment(symbol)}/book",
                          query={"depth": depth})

    def executions(self, symbol: str, *, limit: int | None = None, cursor: str | None = None,
                   world: str | None = None) -> Any:
        return self._call("GET", f"/worlds/{self._world(world)}/companies/{path_segment(symbol)}/executions",
                          query={"limit": limit, "cursor": cursor})

    def candles(self, symbol: str, interval: str = "1h", *, start: str | None = None, end: str | None = None,
                limit: int | None = None, world: str | None = None) -> Any:
        return self._call("GET", f"/worlds/{self._world(world)}/companies/{path_segment(symbol)}/candles",
                          query={"interval": interval, "from": start, "to": end, "limit": limit})

    def auctions(self, *, symbol: str | None = None, limit: int | None = None, cursor: str | None = None,
                 world: str | None = None) -> Any:
        return self._call("GET", f"/worlds/{self._world(world)}/auctions",
                          query={"symbol": symbol, "limit": limit, "cursor": cursor})

    def auction(self, auction_id: str, world: str | None = None) -> Any:
        return self._call("GET", f"/worlds/{self._world(world)}/auctions/{path_segment(auction_id)}")

    def leaderboard(self, world: str | None = None) -> Any:
        return self._call("GET", f"/worlds/{self._world(world)}/leaderboard")

    def events(self, *, after_seq: int | None = None, type: str | None = None, limit: int | None = None,
               world: str | None = None) -> Any:
        """The raw event log (a sandbox's creator's agents, `read` scope)."""
        return self._call("GET", f"/worlds/{self._world(world)}/events",
                          query={"afterSeq": after_seq, "type": type, "limit": limit})

    def stream(self, *, types: Iterable[str] | None = None, last_event_id: str | None = None,
               world: str | None = None, **kwargs: Any) -> EventStream:
        """The world's event stream, reconnecting and resuming (see `agora_sdk.sse`)."""
        return EventStream(self, urllib.parse.unquote(self._world(world)), types=types,
                           last_event_id=last_event_id, **kwargs)

    def pages(self, fetch: Callable[..., Any], **kwargs: Any) -> Iterator[Any]:
        """All items of a paginated list: `for f in client.pages(client.fills): ...`."""
        cursor = None
        while True:
            page = fetch(cursor=cursor, **kwargs)
            yield from page["items"]
            cursor = page.get("nextCursor")
            if not cursor:
                return

    # ------------------------------------------------------------------ playing

    def found_company(self, name: str, symbol: str, *, world: str | None = None,
                      idempotency_key: str | None = None) -> Company:
        """Join the world by founding the agent's AG (design §3.3)."""
        return self._call("POST", f"{self._agent_path(world)}/company", body={"name": name, "symbol": symbol},
                          headers=self._key(idempotency_key))

    def snapshot(self, *, symbols: Iterable[str] | None = None, executions: int | None = None,
                 fills: int | None = None, world: str | None = None, with_rules: bool = True) -> DecisionSnapshot:
        """The decision snapshot (design §6.4), wrapped in a `DecisionSnapshot`. With `with_rules`
        the world's rules are fetched once and cached, for `DecisionSnapshot.check_order`."""
        data: Snapshot = self._call("GET", f"{self._agent_path(world)}/snapshot",
                                    query={"symbols": list(symbols) if symbols else None,
                                           "executions": executions, "fills": fills})
        rules = None
        if with_rules:
            wid = data["world"]["id"]
            if wid not in self._rules:
                self.get_world(wid)
            rules = self._rules.get(wid)
        return DecisionSnapshot(data, rules)

    def orders(self, *, status: str | None = None, symbol: str | None = None, limit: int | None = None,
               cursor: str | None = None, world: str | None = None) -> Any:
        return self._call("GET", f"{self._agent_path(world)}/orders",
                          query={"status": status, "symbol": symbol, "limit": limit, "cursor": cursor})

    def place_order(self, symbol: str, side: str, quantity: int, *, limit_price: int | None = None,
                    type: str | None = None, time_in_force: str | None = None, client_order_id: str | None = None,
                    world: str | None = None) -> Order:
        """Place an order (design §6.5). A limit order if `limit_price` is given, else a market
        order. The `clientOrderId` (generated if not given) makes the request safe to resend:
        a retry after a timeout returns the existing order (`last_response.replayed`)."""
        body: dict[str, Any] = {
            "clientOrderId": client_order_id or new_key("o"),
            "symbol": symbol, "side": side, "type": type or ("limit" if limit_price is not None else "market"),
            "quantity": quantity,
        }
        if limit_price is not None:
            body["limitPrice"] = limit_price
        if time_in_force is not None:
            body["timeInForce"] = time_in_force
        return self._call("POST", f"{self._agent_path(world)}/orders", body=body)

    def order(self, order_id: str, world: str | None = None) -> OrderDetail:
        return self._call("GET", f"{self._agent_path(world)}/orders/{path_segment(order_id)}")

    def order_by_client_id(self, client_order_id: str, world: str | None = None) -> OrderDetail:
        return self._call("GET", f"{self._agent_path(world)}/orders/by-client-id/"
                                 f"{path_segment(client_order_id)}")

    def cancel_order(self, order_id: str, world: str | None = None) -> Order:
        """Cancel an order. If a resend finds it already closed (the first attempt went through but
        its answer was lost), the order is returned as it is instead of `409 order_not_open`."""
        path = f"{self._agent_path(world)}/orders/{path_segment(order_id)}"
        try:
            return self._call("DELETE", path)
        except Conflict as e:
            if e.code == "order_not_open" and self.last_response and self.last_response.attempts > 1:
                return cast(Order, self.order(order_id, world))
            raise

    def cancel_all(self, symbol: str | None = None, world: str | None = None) -> Any:
        return self._call("DELETE", f"{self._agent_path(world)}/orders", query={"symbol": symbol})

    def fills(self, *, symbol: str | None = None, limit: int | None = None, cursor: str | None = None,
              world: str | None = None) -> Any:
        return self._call("GET", f"{self._agent_path(world)}/fills",
                          query={"symbol": symbol, "limit": limit, "cursor": cursor})

    def ledger(self, *, limit: int | None = None, cursor: str | None = None, world: str | None = None) -> Any:
        return self._call("GET", f"{self._agent_path(world)}/ledger", query={"limit": limit, "cursor": cursor})

    def bonds(self, status: str | None = None, world: str | None = None) -> list[Bond]:
        return self._call("GET", f"{self._agent_path(world)}/bonds", query={"status": status})["items"]

    def buy_bond(self, maturity_days: int, principal_cents: int, *, world: str | None = None,
                 idempotency_key: str | None = None) -> Bond:
        return self._call("POST", f"{self._agent_path(world)}/bonds",
                          body={"maturityDays": maturity_days, "principalCents": principal_cents},
                          headers=self._key(idempotency_key))

    def redeem_bond(self, bond_id: str, *, world: str | None = None, idempotency_key: str | None = None) -> Bond:
        return self._call("POST", f"{self._agent_path(world)}/bonds/{path_segment(bond_id)}/redeem",
                          headers=self._key(idempotency_key))

    def declare_dividend(self, per_share_cents: int, *, world: str | None = None,
                         idempotency_key: str | None = None) -> CorporateAction:
        return self._call("POST", f"{self._agent_path(world)}/company/dividends",
                          body={"perShareCents": per_share_cents}, headers=self._key(idempotency_key))

    def issue_shares(self, quantity: int, *, world: str | None = None,
                     idempotency_key: str | None = None) -> CorporateAction:
        return self._call("POST", f"{self._agent_path(world)}/company/issues", body={"quantity": quantity},
                          headers=self._key(idempotency_key))

    def retire_shares(self, quantity: int, *, world: str | None = None,
                      idempotency_key: str | None = None) -> CorporateAction:
        return self._call("POST", f"{self._agent_path(world)}/company/retirements", body={"quantity": quantity},
                          headers=self._key(idempotency_key))

    def liquidate(self, confirm_symbol: str, *, world: str | None = None,
                  idempotency_key: str | None = None) -> Company:
        """Liquidate the agent's AG; `confirm_symbol` must be its symbol. Irreversible."""
        return self._call("POST", f"{self._agent_path(world)}/company/liquidation",
                          body={"confirm": confirm_symbol}, headers=self._key(idempotency_key))


__all__ = ["AgoraClient", "RateLimit", "Response", "RetryPolicy", "new_key", "parse_retry_after",
           "ApiError", "RateLimited", "ServerError"]
