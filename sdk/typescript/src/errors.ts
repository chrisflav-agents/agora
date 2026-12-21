// Errors of the agora SDK. Every error answer of the server is an RFC 9457 problem
// (docs/design.md §6.6); it is thrown as an `ApiError` subclass chosen by the HTTP status, with the
// stable `code` to branch on.

import type { Problem } from "./schema.js";

/** Base class of everything the SDK throws. */
export class AgoraError extends Error {
  override name = "AgoraError";
}

/** The server could not be reached, or the connection broke, after all retries. */
export class TransportError extends AgoraError {
  override name = "TransportError";
}

/** An error answer of the server (a problem document). */
export class ApiError extends AgoraError {
  override name = "ApiError";
  readonly status: number;
  readonly code: string;
  readonly title: string;
  readonly detail: string | undefined;
  readonly field: string | undefined;
  readonly requestId: string | undefined;
  readonly errors: NonNullable<Problem["errors"]>;
  /** Seconds to wait before retrying (`Retry-After`), if the server said. */
  readonly retryAfter: number | undefined;
  readonly problem: Partial<Problem>;
  readonly method: string;
  readonly path: string;

  constructor(
    status: number,
    problem: unknown,
    opts: { method?: string; path?: string; retryAfter?: number | undefined } = {},
  ) {
    const p: Partial<Problem> =
      problem !== null && typeof problem === "object" ? (problem as Partial<Problem>) : {};
    const code = p.code ?? `http_${status}`;
    let text = `${status} ${code}`;
    if (p.detail ?? p.title) text += `: ${p.detail ?? p.title}`;
    if (p.field) text += ` (field ${p.field})`;
    if (opts.method) text += ` [${opts.method} ${opts.path ?? ""}${p.requestId ? `, request ${p.requestId}` : ""}]`;
    super(text);
    this.status = status;
    this.code = code;
    this.title = p.title ?? "";
    this.detail = p.detail;
    this.field = p.field;
    this.requestId = p.requestId;
    this.errors = p.errors ?? [];
    this.retryAfter = opts.retryAfter;
    this.problem = p;
    this.method = opts.method ?? "";
    this.path = opts.path ?? "";
  }
}

/** 400: malformed or invalid request (`invalid_request`, `invalid_parameter`). */
export class BadRequest extends ApiError {
  override name = "BadRequest";
}
/** 401: the token is missing, unknown, expired or revoked. Retrying does not help. */
export class Unauthenticated extends ApiError {
  override name = "Unauthenticated";
}
/** 403: e.g. `insufficient_scope` (the token lacks `trade` or `clock`). */
export class Forbidden extends ApiError {
  override name = "Forbidden";
}
/** 404: the resource does not exist or is not visible to this token. */
export class NotFound extends ApiError {
  override name = "NotFound";
}
/** 409: e.g. `cancel_locked`, `order_not_open`, `already_joined`, `idempotency_conflict`. */
export class Conflict extends ApiError {
  override name = "Conflict";
}
/** 422: the game rules refused the command (`insufficient_cash`, `invalid_tick`, …). */
export class RuleViolation extends ApiError {
  override name = "RuleViolation";
}
/** 429: a rate limit is exhausted; `retryAfter` says how long to wait (seconds). */
export class RateLimited extends ApiError {
  override name = "RateLimited";
}
/** 5xx: `internal` or `unavailable`. */
export class ServerError extends ApiError {
  override name = "ServerError";
}

const BY_STATUS: Record<number, typeof ApiError> = {
  400: BadRequest,
  401: Unauthenticated,
  403: Forbidden,
  404: NotFound,
  409: Conflict,
  422: RuleViolation,
  429: RateLimited,
};

export function errorFor(
  status: number,
  problem: unknown,
  opts: { method?: string; path?: string; retryAfter?: number | undefined } = {},
): ApiError {
  const cls = BY_STATUS[status] ?? (status >= 500 ? ServerError : ApiError);
  return new cls(status, problem, opts);
}
