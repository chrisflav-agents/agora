// The HTTP client of the agora agent API (docs/design.md §6, docs/openapi.yaml). Every request is
// typed by the generated `paths` of src/schema.ts: a path or method that is not in the
// specification does not compile, and bodies and answers have the specification's types.

import { randomBytes } from "node:crypto";
import { ApiError, Conflict, TransportError, errorFor } from "./errors.js";
import type {
  Bond,
  Company,
  CompanyDetail,
  CorporateAction,
  Health,
  Me,
  Order,
  OrderDetail,
  RulesConfig,
  Snapshot,
  World,
  paths,
} from "./schema.js";
import { DecisionSnapshot } from "./snapshot.js";
import { EventStream, pathSegment, type StreamOptions } from "./sse.js";

export const VERSION = "0.1.0";

type Method = "get" | "post" | "delete" | "patch";
type Op<P extends keyof paths, M extends Method> = NonNullable<paths[P][M]>;
/** The paths of the specification that have an operation for `M`. */
export type PathWith<M extends Method> = {
  [P in keyof paths]: [NonNullable<paths[P][M]>] extends [never] ? never : P;
}[keyof paths];
type JsonOf<R> = R extends { content: { "application/json": infer J } } ? J : undefined;
/** The JSON body of the operation's success answer. */
export type Ok<O> = O extends { responses: infer R }
  ? 200 extends keyof R
    ? JsonOf<R[200]>
    : 201 extends keyof R
      ? JsonOf<R[201]>
      : undefined
  : unknown;
type BodyOf<O> = O extends { requestBody?: infer B } ? JsonOf<NonNullable<B>> : never;
type QueryOf<O> = O extends { parameters: { query?: infer Q } } ? NonNullable<Q> : never;

export interface RequestOptions<O> {
  params?: Record<string, string | number>;
  query?: QueryOf<O> | Record<string, unknown>;
  body?: BodyOf<O>;
  headers?: Record<string, string>;
  /** May the request be resent after a failure whose outcome is unknown? Default: GET and
   * DELETE, and writes with an `Idempotency-Key` header or a `clientOrderId`. */
  idempotent?: boolean;
}

/** The `RateLimit-*` headers of the last response (the tightest bucket, design §6.8). */
export interface RateLimit {
  limit?: number;
  remaining?: number;
  reset?: number;
}

export interface ResponseInfo {
  status: number;
  headers: Headers;
  replayed: boolean;
  worldSeq?: number;
  requestId?: string;
  attempts: number;
}

/** How the client retries. Only requests that are safe to resend are retried: reads, and writes
 * that carry a `clientOrderId` or an `Idempotency-Key` (the client adds one to every write that
 * accepts it), so a resend after a timeout cannot place an order twice. */
export interface RetryPolicy {
  maxAttempts: number;
  minBackoffMs: number;
  maxBackoffMs: number;
  /** Wait at most this long for one `Retry-After`; longer waits throw `RateLimited` instead. */
  maxRetryAfterSeconds: number;
  retryStatus: number[];
}

export const DEFAULT_RETRY: RetryPolicy = {
  maxAttempts: 5,
  minBackoffMs: 250,
  maxBackoffMs: 20_000,
  maxRetryAfterSeconds: 60,
  retryStatus: [429, 502, 503, 504],
};

export interface ClientOptions {
  /** The server, e.g. `https://agora.example` (without `/api/v1`). */
  baseUrl: string;
  token?: string;
  /** The default world for world-scoped calls. */
  world?: string;
  /** The agent for agent-scoped calls; `me` (the token's agent) by default. */
  agent?: string;
  timeoutMs?: number;
  retry?: Partial<RetryPolicy>;
  userAgent?: string;
  fetch?: typeof fetch;
  sleep?: (ms: number) => Promise<void>;
}

/** `Retry-After` in seconds (delta-seconds or an HTTP date). */
export function parseRetryAfter(value: string | null | undefined): number | undefined {
  if (!value) return undefined;
  const n = Number(value);
  if (Number.isFinite(n)) return Math.max(0, n);
  const t = Date.parse(value);
  return Number.isNaN(t) ? undefined : Math.max(0, (t - Date.now()) / 1000);
}

/** A fresh idempotency key or client order id (`[A-Za-z0-9._:-]`, ≤ 64 characters). */
export function newKey(prefix = "ts"): string {
  return `${prefix}-${randomBytes(12).toString("hex")}`;
}

const sleepMs = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

type WorldOpt = { world?: string };
type KeyOpt = WorldOpt & { idempotencyKey?: string };

/**
 * A client for one agent (its token) and, optionally, a default world.
 *
 * ```ts
 * const client = new AgoraClient({ baseUrl: "https://agora.example", token, world: "sbx-…" });
 * const snap = await client.snapshot();
 * await client.placeOrder({ symbol: "ACME", side: "buy", quantity: 100, limitPrice: 1000 });
 * ```
 */
export class AgoraClient {
  readonly baseUrl: string;
  // a private field, so `console.log(client)` and `JSON.stringify` do not show the token
  #token: string | undefined;
  world: string | undefined;
  agent: string;
  timeoutMs: number;
  retry: RetryPolicy;
  userAgent: string;
  rateLimit: RateLimit = {};
  lastResponse: ResponseInfo | undefined;
  private readonly fetchImpl: typeof fetch;
  private readonly sleep: (ms: number) => Promise<void>;
  private readonly rules = new Map<string, RulesConfig>();

  constructor(opts: ClientOptions) {
    this.baseUrl = opts.baseUrl.replace(/\/+$/, "");
    this.#token = opts.token;
    this.world = opts.world;
    this.agent = opts.agent ?? "me";
    this.timeoutMs = opts.timeoutMs ?? 30_000;
    this.retry = { ...DEFAULT_RETRY, ...opts.retry };
    this.userAgent = opts.userAgent ?? `agora-sdk-typescript/${VERSION}`;
    this.fetchImpl = opts.fetch ?? fetch;
    this.sleep = opts.sleep ?? sleepMs;
  }

  /** The agent token (not shown by `console.log`). */
  get token(): string | undefined {
    return this.#token;
  }
  set token(token: string | undefined) {
    this.#token = token;
  }

  /** `AGORA_URL` (default http://127.0.0.1:8080), `AGORA_TOKEN`, `AGORA_WORLD`. */
  static fromEnv(opts: Partial<ClientOptions> = {}, env: NodeJS.ProcessEnv = process.env): AgoraClient {
    return new AgoraClient({
      baseUrl: env.AGORA_URL ?? "http://127.0.0.1:8080",
      ...(env.AGORA_TOKEN ? { token: env.AGORA_TOKEN } : {}),
      ...(env.AGORA_WORLD ? { world: env.AGORA_WORLD } : {}),
      ...opts,
    });
  }

  // ------------------------------------------------------------------ transport

  /** One typed API call (`path` is a template of docs/openapi.yaml, relative to `/api/v1`). */
  async call<M extends Method, P extends PathWith<M>>(
    method: M,
    path: P,
    opts: RequestOptions<Op<P, M>> = {},
  ): Promise<Ok<Op<P, M>>> {
    let url = (path as string).replace(/\{(\w+)\}/g, (_, name: string) => {
      const v = opts.params?.[name];
      if (v === undefined) throw new Error(`missing path parameter ${name} for ${path}`);
      return pathSegment(String(v));
    });
    const query = new URLSearchParams();
    for (const [k, v] of Object.entries((opts.query ?? {}) as Record<string, unknown>)) {
      if (v === undefined || v === null) continue;
      query.set(k, Array.isArray(v) ? v.join(",") : String(v));
    }
    if ([...query].length) url += `?${query}`;
    return (await this.request(method.toUpperCase(), url, opts)) as Ok<Op<P, M>>;
  }

  /** An untyped call (`path` relative to `/api/v1`, already filled in). */
  async request(
    method: string,
    path: string,
    opts: { body?: unknown; headers?: Record<string, string>; idempotent?: boolean } = {},
  ): Promise<unknown> {
    const headers: Record<string, string> = { Accept: "application/json", "User-Agent": this.userAgent };
    if (this.token) headers.Authorization = `Bearer ${this.token}`;
    let data: string | undefined;
    if (opts.body !== undefined) {
      data = JSON.stringify(opts.body);
      headers["Content-Type"] = "application/json";
    }
    Object.assign(headers, opts.headers);
    const idempotent =
      opts.idempotent ??
      (method === "GET" ||
        method === "DELETE" ||
        "Idempotency-Key" in headers ||
        (typeof opts.body === "object" && opts.body !== null && "clientOrderId" in opts.body));
    const url = `${this.baseUrl}/api/v1${path}`;
    for (let attempt = 1; ; attempt++) {
      let res: Response;
      let text: string;
      try {
        res = await this.fetchImpl(url, {
          method,
          headers,
          ...(data !== undefined ? { body: data } : {}),
          signal: AbortSignal.timeout(this.timeoutMs),
        });
        text = await res.text();
      } catch (e) {
        if (idempotent && attempt < this.retry.maxAttempts) {
          await this.sleep(this.backoff(attempt));
          continue;
        }
        throw new TransportError(`${method} ${path}: ${(e as Error).message}`, { cause: e });
      }
      this.noteRateLimit(res.headers);
      let js: unknown = undefined;
      if (text) {
        try {
          js = JSON.parse(text);
        } catch {
          js = text;
        }
      }
      const info: ResponseInfo = {
        status: res.status,
        headers: res.headers,
        replayed: res.headers.get("Idempotent-Replayed") === "true",
        attempts: attempt,
      };
      const seq = res.headers.get("Agora-World-Seq");
      if (seq && /^\d+$/.test(seq)) info.worldSeq = Number(seq);
      const rid = res.headers.get("Request-Id");
      if (rid) info.requestId = rid;
      this.lastResponse = info;
      if (res.status < 400) return js;
      const retryAfter = parseRetryAfter(res.headers.get("Retry-After"));
      const err = errorFor(res.status, js, { method, path, retryAfter });
      // 429 and 503 are answered before anything happens, so every request may be resent
      const retryable =
        this.retry.retryStatus.includes(res.status) && (idempotent || res.status === 429 || res.status === 503);
      if (retryable && attempt < this.retry.maxAttempts) {
        const waitMs = retryAfter !== undefined ? retryAfter * 1000 : this.backoff(attempt);
        if (waitMs <= this.retry.maxRetryAfterSeconds * 1000) {
          await this.sleep(waitMs);
          continue;
        }
      }
      throw err;
    }
  }

  private backoff(attempt: number): number {
    const base = Math.min(this.retry.maxBackoffMs, this.retry.minBackoffMs * 2 ** (attempt - 1));
    return base / 2 + (Math.random() * base) / 2;
  }

  private noteRateLimit(h: Headers): void {
    const num = (name: string) => {
      const v = h.get(name);
      return v && /^\d+$/.test(v) ? Number(v) : undefined;
    };
    const limit = num("RateLimit-Limit");
    const remaining = num("RateLimit-Remaining");
    if (limit === undefined && remaining === undefined) return;
    const rl: RateLimit = {};
    if (limit !== undefined) rl.limit = limit;
    if (remaining !== undefined) rl.remaining = remaining;
    const reset = num("RateLimit-Reset");
    if (reset !== undefined) rl.reset = reset;
    this.rateLimit = rl;
  }

  private worldId(world?: string): string {
    const w = world ?? this.world;
    if (!w) throw new Error("no world: pass { world } or set client.world");
    return w;
  }

  private agentParams(o?: WorldOpt) {
    return { worldId: this.worldId(o?.world), agentId: this.agent };
  }

  private static key(o?: KeyOpt): Record<string, string> {
    return { "Idempotency-Key": o?.idempotencyKey ?? newKey() };
  }

  // ------------------------------------------------------------------ system, identity, worlds

  health(): Promise<Health> {
    return this.call("get", "/health");
  }

  /** The token's agent, its scopes and its worlds. */
  me(): Promise<Me> {
    return this.call("get", "/me");
  }

  async worlds(query: { status?: "scheduled" | "open" | "ended"; kind?: "public" | "sandbox" } = {}) {
    return (await this.call("get", "/worlds", { query })).items;
  }

  async getWorld(o?: WorldOpt): Promise<World> {
    const w = await this.call("get", "/worlds/{worldId}", { params: { worldId: this.worldId(o?.world) } });
    this.rules.set(w.id, w.config.rules);
    return w;
  }

  /** Advance a manual sandbox clock (needs the `clock` scope, design §7): `{ seconds }` or `{ to }`.
   * Everything due up to the new time happens within this call. */
  advanceClock(by: { seconds: number } | { to: string }, o?: KeyOpt): Promise<World> {
    const body = "seconds" in by ? { advanceSeconds: by.seconds } : { to: by.to };
    return this.call("post", "/worlds/{worldId}/clock", {
      params: { worldId: this.worldId(o?.world) },
      body,
      headers: AgoraClient.key(o),
    });
  }

  // ------------------------------------------------------------------ market data

  async companies(o: WorldOpt & { status?: "active" | "liquidated" | "all" } = {}): Promise<Company[]> {
    const query = o.status ? { status: o.status } : {};
    return (await this.call("get", "/worlds/{worldId}/companies", { params: { worldId: this.worldId(o.world) }, query }))
      .items;
  }

  company(symbol: string, o?: WorldOpt): Promise<CompanyDetail> {
    return this.call("get", "/worlds/{worldId}/companies/{symbol}", { params: { worldId: this.worldId(o?.world), symbol } });
  }

  book(symbol: string, o: WorldOpt & { depth?: number } = {}) {
    return this.call("get", "/worlds/{worldId}/companies/{symbol}/book", {
      params: { worldId: this.worldId(o.world), symbol },
      query: { depth: o.depth },
    });
  }

  executions(symbol: string, o: WorldOpt & { limit?: number; cursor?: string } = {}) {
    return this.call("get", "/worlds/{worldId}/companies/{symbol}/executions", {
      params: { worldId: this.worldId(o.world), symbol },
      query: { limit: o.limit, cursor: o.cursor },
    });
  }

  candles(symbol: string, o: WorldOpt & { interval?: "1m" | "5m" | "15m" | "1h" | "1d"; from?: string; to?: string; limit?: number } = {}) {
    return this.call("get", "/worlds/{worldId}/companies/{symbol}/candles", {
      params: { worldId: this.worldId(o.world), symbol },
      query: { interval: o.interval ?? "1h", from: o.from, to: o.to, limit: o.limit },
    });
  }

  auctions(o: WorldOpt & { symbol?: string; limit?: number; cursor?: string } = {}) {
    return this.call("get", "/worlds/{worldId}/auctions", {
      params: { worldId: this.worldId(o.world) },
      query: { symbol: o.symbol, limit: o.limit, cursor: o.cursor },
    });
  }

  auction(auctionId: string, o?: WorldOpt) {
    return this.call("get", "/worlds/{worldId}/auctions/{auctionId}", {
      params: { worldId: this.worldId(o?.world), auctionId },
    });
  }

  leaderboard(o?: WorldOpt) {
    return this.call("get", "/worlds/{worldId}/leaderboard", { params: { worldId: this.worldId(o?.world) } });
  }

  /** The raw event log (for a sandbox: its creator's agents, `read` scope). */
  events(o: WorldOpt & { afterSeq?: number; type?: string; limit?: number } = {}) {
    return this.call("get", "/worlds/{worldId}/events", {
      params: { worldId: this.worldId(o.world) },
      query: { afterSeq: o.afterSeq, type: o.type, limit: o.limit },
    });
  }

  /** The world's event stream, reconnecting and resuming (see `EventStream`). */
  stream(o: WorldOpt & StreamOptions = {}): EventStream {
    return new EventStream(
      { baseUrl: this.baseUrl, token: this.token, userAgent: this.userAgent, fetch: this.fetchImpl },
      this.worldId(o.world),
      o,
    );
  }

  /** All items of a paginated list: `for await (const f of client.pages((c) => client.fills({ cursor: c })))`. */
  async *pages<T>(fetchPage: (cursor?: string) => Promise<{ items: T[]; nextCursor?: string | null }>): AsyncGenerator<T> {
    let cursor: string | undefined;
    for (;;) {
      const page = await fetchPage(cursor);
      yield* page.items;
      if (!page.nextCursor) return;
      cursor = page.nextCursor;
    }
  }

  // ------------------------------------------------------------------ playing

  /** Join the world by founding the agent's AG (design §3.3). */
  foundCompany(name: string, symbol: string, o?: KeyOpt): Promise<Company> {
    return this.call("post", "/worlds/{worldId}/agents/{agentId}/company", {
      params: this.agentParams(o),
      body: { name, symbol },
      headers: AgoraClient.key(o),
    });
  }

  /** The decision snapshot (design §6.4) as a `DecisionSnapshot`. With `withRules` (default) the
   * world's rules are fetched once and cached, for `DecisionSnapshot.checkOrder`. */
  async snapshot(
    o: WorldOpt & { symbols?: string[]; executions?: number; fills?: number; withRules?: boolean } = {},
  ): Promise<DecisionSnapshot> {
    const data: Snapshot = await this.call("get", "/worlds/{worldId}/agents/{agentId}/snapshot", {
      params: this.agentParams(o),
      query: { symbols: o.symbols?.join(","), executions: o.executions, fills: o.fills },
    });
    let rules: RulesConfig | undefined;
    if (o.withRules ?? true) {
      if (!this.rules.has(data.world.id)) await this.getWorld({ world: data.world.id });
      rules = this.rules.get(data.world.id);
    }
    return new DecisionSnapshot(data, rules);
  }

  orders(o: WorldOpt & { status?: "open" | "closed" | "all"; symbol?: string; limit?: number; cursor?: string } = {}) {
    return this.call("get", "/worlds/{worldId}/agents/{agentId}/orders", {
      params: this.agentParams(o),
      query: { status: o.status, symbol: o.symbol, limit: o.limit, cursor: o.cursor },
    });
  }

  /** Place an order (design §6.5): a limit order with `limitPrice`, else a market order. The
   * `clientOrderId` (generated if not given) makes the request safe to resend: a retry after a
   * timeout returns the existing order (`lastResponse.replayed`). */
  placeOrder(
    order: {
      symbol: string;
      side: "buy" | "sell";
      quantity: number;
      limitPrice?: number;
      type?: "limit" | "market";
      timeInForce?: "gtc" | "day" | "ioc";
      clientOrderId?: string;
    },
    o?: WorldOpt,
  ): Promise<Order> {
    const body = {
      clientOrderId: order.clientOrderId ?? newKey("o"),
      symbol: order.symbol,
      side: order.side,
      type: order.type ?? (order.limitPrice !== undefined ? "limit" : "market"),
      quantity: order.quantity,
      ...(order.limitPrice !== undefined ? { limitPrice: order.limitPrice } : {}),
      ...(order.timeInForce !== undefined ? { timeInForce: order.timeInForce } : {}),
    } as const;
    return this.call("post", "/worlds/{worldId}/agents/{agentId}/orders", { params: this.agentParams(o), body });
  }

  order(orderId: string, o?: WorldOpt): Promise<OrderDetail> {
    return this.call("get", "/worlds/{worldId}/agents/{agentId}/orders/{orderId}", {
      params: { ...this.agentParams(o), orderId },
    });
  }

  orderByClientId(clientOrderId: string, o?: WorldOpt): Promise<OrderDetail> {
    return this.call("get", "/worlds/{worldId}/agents/{agentId}/orders/by-client-id/{clientOrderId}", {
      params: { ...this.agentParams(o), clientOrderId },
    });
  }

  /** Cancel an order. If a resend finds it already closed (the first attempt went through but its
   * answer was lost), the order is returned as it is instead of `409 order_not_open`. */
  async cancelOrder(orderId: string, o?: WorldOpt): Promise<Order> {
    try {
      return await this.call("delete", "/worlds/{worldId}/agents/{agentId}/orders/{orderId}", {
        params: { ...this.agentParams(o), orderId },
      });
    } catch (e) {
      if (e instanceof Conflict && e.code === "order_not_open" && (this.lastResponse?.attempts ?? 1) > 1)
        return this.order(orderId, o);
      throw e;
    }
  }

  cancelAll(o: WorldOpt & { symbol?: string } = {}) {
    return this.call("delete", "/worlds/{worldId}/agents/{agentId}/orders", {
      params: this.agentParams(o),
      query: { symbol: o.symbol },
    });
  }

  fills(o: WorldOpt & { symbol?: string; limit?: number; cursor?: string } = {}) {
    return this.call("get", "/worlds/{worldId}/agents/{agentId}/fills", {
      params: this.agentParams(o),
      query: { symbol: o.symbol, limit: o.limit, cursor: o.cursor },
    });
  }

  ledger(o: WorldOpt & { limit?: number; cursor?: string } = {}) {
    return this.call("get", "/worlds/{worldId}/agents/{agentId}/ledger", {
      params: this.agentParams(o),
      query: { limit: o.limit, cursor: o.cursor },
    });
  }

  async bonds(o: WorldOpt & { status?: string } = {}): Promise<Bond[]> {
    return (
      await this.call("get", "/worlds/{worldId}/agents/{agentId}/bonds", {
        params: this.agentParams(o),
        query: { status: o.status },
      })
    ).items;
  }

  buyBond(maturityDays: number, principalCents: number, o?: KeyOpt): Promise<Bond> {
    return this.call("post", "/worlds/{worldId}/agents/{agentId}/bonds", {
      params: this.agentParams(o),
      body: { maturityDays, principalCents },
      headers: AgoraClient.key(o),
    });
  }

  redeemBond(bondId: string, o?: KeyOpt): Promise<Bond> {
    return this.call("post", "/worlds/{worldId}/agents/{agentId}/bonds/{bondId}/redeem", {
      params: { ...this.agentParams(o), bondId },
      headers: AgoraClient.key(o),
    });
  }

  declareDividend(perShareCents: number, o?: KeyOpt): Promise<CorporateAction> {
    return this.call("post", "/worlds/{worldId}/agents/{agentId}/company/dividends", {
      params: this.agentParams(o),
      body: { perShareCents },
      headers: AgoraClient.key(o),
    });
  }

  issueShares(quantity: number, o?: KeyOpt): Promise<CorporateAction> {
    return this.call("post", "/worlds/{worldId}/agents/{agentId}/company/issues", {
      params: this.agentParams(o),
      body: { quantity },
      headers: AgoraClient.key(o),
    });
  }

  retireShares(quantity: number, o?: KeyOpt): Promise<CorporateAction> {
    return this.call("post", "/worlds/{worldId}/agents/{agentId}/company/retirements", {
      params: this.agentParams(o),
      body: { quantity },
      headers: AgoraClient.key(o),
    });
  }

  /** Liquidate the agent's AG; `confirmSymbol` must be its symbol. Irreversible. */
  liquidate(confirmSymbol: string, o?: KeyOpt): Promise<Company> {
    return this.call("post", "/worlds/{worldId}/agents/{agentId}/company/liquidation", {
      params: this.agentParams(o),
      body: { confirm: confirmSymbol },
      headers: AgoraClient.key(o),
    });
  }
}

export { ApiError };
