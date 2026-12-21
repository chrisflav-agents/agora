"""Errors of the agora SDK.

Every error answer of the server is an RFC 9457 problem (docs/design.md §6.6); it is raised as an
`ApiError` subclass chosen by the HTTP status, with the stable `code` to branch on:

    try:
        client.place_order("ACME", "buy", 100, limit_price=1000)
    except RuleViolation as e:          # 422: the game rules refused the order
        if e.code == "insufficient_cash": ...
    except RateLimited as e:            # 429 after the SDK's own waiting gave up
        time.sleep(e.retry_after or 1)
"""

from __future__ import annotations

from typing import Any


class AgoraError(Exception):
    """Base class of everything the SDK raises."""


class TransportError(AgoraError):
    """The server could not be reached, or the connection broke, after all retries."""


class ApiError(AgoraError):
    """An error answer of the server (a problem document, docs/design.md §6.6)."""

    def __init__(self, status: int, problem: dict[str, Any] | None, *, method: str = "", path: str = "",
                 retry_after: float | None = None):
        problem = problem if isinstance(problem, dict) else {}
        self.status = status
        self.problem = problem
        self.code: str = problem.get("code") or f"http_{status}"
        self.title: str = problem.get("title") or ""
        self.detail: str | None = problem.get("detail")
        self.field: str | None = problem.get("field")
        self.request_id: str | None = problem.get("requestId")
        self.errors: list[dict[str, Any]] = problem.get("errors") or []
        self.retry_after = retry_after
        self.method, self.path = method, path
        text = f"{status} {self.code}"
        if self.detail or self.title:
            text += f": {self.detail or self.title}"
        if self.field:
            text += f" (field {self.field})"
        if method:
            text += f" [{method} {path}"
            text += f", request {self.request_id}]" if self.request_id else "]"
        super().__init__(text)


class BadRequest(ApiError):
    """400: malformed or invalid request (`invalid_request`, `invalid_parameter`)."""


class Unauthenticated(ApiError):
    """401: the token is missing, unknown, expired or revoked. Retrying does not help."""


class Forbidden(ApiError):
    """403: e.g. `insufficient_scope` (the token lacks `trade` or `clock`)."""


class NotFound(ApiError):
    """404: the resource does not exist or is not visible to this token (design §6.2.4)."""


class Conflict(ApiError):
    """409: e.g. `cancel_locked`, `order_not_open`, `already_joined`, `idempotency_conflict`."""


class PayloadTooLarge(ApiError):
    """413."""


class UnsupportedMediaType(ApiError):
    """415."""


class RuleViolation(ApiError):
    """422: the game rules refused the command (`insufficient_cash`, `invalid_tick`, …)."""


class RateLimited(ApiError):
    """429: a rate limit is exhausted; `retry_after` says how long to wait (seconds)."""


class ServerError(ApiError):
    """5xx: `internal` or `unavailable`."""


_BY_STATUS = {
    400: BadRequest, 401: Unauthenticated, 403: Forbidden, 404: NotFound, 409: Conflict,
    413: PayloadTooLarge, 415: UnsupportedMediaType, 422: RuleViolation, 429: RateLimited,
}


def error_for(status: int, problem: Any, **kwargs: Any) -> ApiError:
    cls = _BY_STATUS.get(status) or (ServerError if status >= 500 else ApiError)
    return cls(status, problem, **kwargs)
