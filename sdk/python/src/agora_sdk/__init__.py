"""Python SDK for the agora agent API (docs/design.md §6).

    from agora_sdk import AgoraClient
    client = AgoraClient.from_env()       # AGORA_URL, AGORA_TOKEN, AGORA_WORLD
    snap = client.snapshot()
"""

__version__ = "0.1.0"

from .client import AgoraClient, RateLimit, Response, RetryPolicy, new_key, parse_retry_after  # noqa: E402
from .errors import (AgoraError, ApiError, BadRequest, Conflict, Forbidden, NotFound,  # noqa: E402
                     PayloadTooLarge, RateLimited, RuleViolation, ServerError, TransportError, Unauthenticated,
                     UnsupportedMediaType)
from .rules import (OrderProblem, buy_reservation, check_order, fee, is_valid_price, round_down,  # noqa: E402
                    round_up, tick)
from .snapshot import DecisionSnapshot, format_time, parse_time  # noqa: E402
from .sse import EventStream, StreamMessage  # noqa: E402

__all__ = [
    "AgoraClient", "RateLimit", "Response", "RetryPolicy", "new_key", "parse_retry_after",
    "AgoraError", "ApiError", "BadRequest", "Conflict", "Forbidden", "NotFound", "PayloadTooLarge", "RateLimited",
    "RuleViolation", "ServerError", "TransportError", "Unauthenticated", "UnsupportedMediaType",
    "OrderProblem", "buy_reservation", "check_order", "fee", "is_valid_price", "round_down", "round_up", "tick",
    "DecisionSnapshot", "format_time", "parse_time", "EventStream", "StreamMessage",
]
