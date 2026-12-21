"""The event-stream helper (docs/design.md §6.9).

`EventStream` reads `GET /worlds/{worldId}/stream` and yields its messages. When the connection
drops it reconnects with `Last-Event-ID` (the last id it saw), waiting with exponential backoff
and jitter; the server then replays what was missed or sends `resync` (re-read state over REST).
A `401` (token revoked or expired) ends the stream with `Unauthenticated`; a `404` with
`NotFound`; a `429` waits `Retry-After`.

    for msg in client.stream(types=["auction.cleared", "order", "fill"]):
        if msg.event == "resync": refresh_from_rest()
        ...
"""

from __future__ import annotations

import http.client
import json
import logging
import random
import socket
import threading
import time
import urllib.parse
from dataclasses import dataclass
from typing import TYPE_CHECKING, Any, Iterable, Iterator

from .errors import RateLimited, TransportError, error_for

if TYPE_CHECKING:
    from .client import AgoraClient

log = logging.getLogger("agora_sdk")


@dataclass
class StreamMessage:
    """One server-sent event: `id` (`<seq>.<k>`, None for derived messages), `event` (the type) and
    `data` (the parsed JSON, a `StreamEvent`)."""

    id: str | None
    event: str
    data: Any

    @property
    def seq(self) -> int | None:
        """The world event sequence number of the message (None for derived messages)."""
        return int(self.id.split(".")[0]) if self.id else None


class EventStream:
    """An auto-reconnecting iterator over a world's event stream. Close it from any thread.

    `reconnect=False` ends the iteration (or raises) when the connection ends; `max_reconnects`
    gives up after that many reconnects without a message in between (default: never)."""

    def __init__(self, client: "AgoraClient", world: str, *, types: Iterable[str] | None = None,
                 last_event_id: str | None = None, reconnect: bool = True, min_backoff: float = 0.5,
                 max_backoff: float = 30.0, read_timeout: float = 30.0, max_reconnects: int | None = None):
        self.client = client
        self.world = world
        self.types = list(types) if types else None
        #: The id of the last message received; sent as `Last-Event-ID` on reconnect.
        self.last_event_id = last_event_id
        self.reconnect = reconnect
        self.min_backoff, self.max_backoff = min_backoff, max_backoff
        self.read_timeout = read_timeout
        self.max_reconnects = max_reconnects
        #: Number of connections made so far.
        self.connections = 0
        self._closed = threading.Event()
        self._conn: http.client.HTTPConnection | None = None
        self._sock: socket.socket | None = None

    def close(self) -> None:
        self._closed.set()
        sock = self._sock
        if sock is not None:
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    @property
    def closed(self) -> bool:
        return self._closed.is_set()

    def __enter__(self) -> "EventStream":
        return self

    def __exit__(self, *exc: Any) -> None:
        self.close()

    def __iter__(self) -> Iterator[StreamMessage]:
        # reconnects since the last message: `max_reconnects` bounds these, not all connections
        failures = 0
        while not self._closed.is_set():
            try:
                resp = self._connect()
            except (RateLimited, TransportError) as e:
                if not self.reconnect or self._exhausted(failures):
                    raise
                failures += 1
                retry_after = e.retry_after if isinstance(e, RateLimited) else None
                self._sleep(retry_after or self._backoff(failures))
                continue
            got_any = False
            try:
                for msg in self._read(resp):
                    got_any = True
                    if msg.id:
                        self.last_event_id = msg.id
                    yield msg
            except (OSError, http.client.HTTPException) as e:
                log.info("event stream broke: %s", e)
            finally:
                self._disconnect()
            if self._closed.is_set() or not self.reconnect:
                return
            failures = 0 if got_any else failures + 1
            if self._exhausted(failures):
                return
            self._sleep(self._backoff(failures))

    def _exhausted(self, failures: int) -> bool:
        return self.max_reconnects is not None and failures > self.max_reconnects

    def _backoff(self, failures: int) -> float:
        base = min(self.max_backoff, self.min_backoff * (2 ** min(failures, 16)))
        return base / 2 + random.random() * base / 2

    def _sleep(self, seconds: float) -> None:
        self._closed.wait(seconds)

    def _connect(self) -> http.client.HTTPResponse:
        client = self.client
        u = urllib.parse.urlsplit(client.base_url)
        from .client import path_segment
        path = f"{u.path.rstrip('/')}/api/v1/worlds/{path_segment(self.world)}/stream"
        if self.types:
            path += "?" + urllib.parse.urlencode({"types": ",".join(self.types)})
        headers = {"Accept": "text/event-stream", "User-Agent": client.user_agent}
        if client.token:
            headers["Authorization"] = f"Bearer {client.token}"
        if self.last_event_id:
            headers["Last-Event-ID"] = self.last_event_id
        cls = http.client.HTTPSConnection if u.scheme == "https" else http.client.HTTPConnection
        conn = cls(u.hostname or "localhost", u.port, timeout=self.read_timeout)
        self._conn = conn
        self.connections += 1
        try:
            conn.connect()
            self._sock = conn.sock
            if self._closed.is_set():
                raise OSError("closed")
            conn.request("GET", path, headers=headers)
            resp = conn.getresponse()
        except (OSError, http.client.HTTPException) as e:
            self._disconnect()
            raise TransportError(f"event stream: {e}") from e
        if resp.status != 200:
            body = resp.read()
            self._disconnect()
            try:
                problem = json.loads(body)
            except ValueError:
                problem = None
            from .client import parse_retry_after
            err = error_for(resp.status, problem, method="GET", path=path,
                            retry_after=parse_retry_after(resp.headers.get("Retry-After")))
            if resp.status >= 500:
                raise TransportError(str(err)) from err
            raise err
        return resp

    def _disconnect(self) -> None:
        conn, self._conn, self._sock = self._conn, None, None
        if conn is not None:
            conn.close()

    def _read(self, resp: http.client.HTTPResponse) -> Iterator[StreamMessage]:
        fields: dict[str, str] = {}
        data: list[str] = []
        while not self._closed.is_set():
            raw = resp.readline()
            if not raw:
                return
            line = raw.decode("utf-8").rstrip("\r\n")
            if line == "":
                if data or fields:
                    text = "\n".join(data)
                    try:
                        parsed = json.loads(text) if text else None
                    except ValueError:
                        parsed = text
                    event = fields.get("event") or "message"
                    yield StreamMessage(fields.get("id"), event, parsed)
                fields, data = {}, []
                continue
            if line.startswith(":"):
                continue
            key, _, value = line.partition(":")
            value = value[1:] if value.startswith(" ") else value
            if key == "data":
                data.append(value)
            elif key in ("id", "event", "retry"):
                fields[key] = value
