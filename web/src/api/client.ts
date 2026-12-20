// The typed fetch wrapper of docs/design.md §8.1: paths, parameters, bodies and responses are
// typed from docs/openapi.yaml (schema.d.ts); it sends the session's CSRF token on every unsafe
// request, turns problem details into `ApiError`, and retries 429 (and 503 for reads) after
// `Retry-After`. A write refused with `403 csrf_failed` (a stale token, e.g. after logging in again
// in another tab) reads the session once more and is repeated if it is still the same account's. Cookies are same-origin only; no credential is ever stored by the UI itself.

import type { components, paths } from "./schema";

type Session = components["schemas"]["Session"];

export const API_BASE = "/api/v1";

type Method = "get" | "post" | "patch" | "delete";
type Op<P extends keyof paths, M extends Method> = NonNullable<paths[P][M]>;
/** The paths that have an operation for `M`. */
export type PathFor<M extends Method> = {
  [P in keyof paths]: paths[P][M] extends undefined | never ? never : P;
}[keyof paths];

type ParamsOf<O> = O extends { parameters: infer X } ? X : never;
type PathParams<O> = ParamsOf<O> extends { path: infer X } ? (X extends undefined ? never : X) : never;
type QueryParams<O> = ParamsOf<O> extends { query?: infer X } ? X : never;
/** Query parameters may be given as `undefined` (and are then left out). */
type Loose<Q> = { [K in keyof Q]?: Q[K] | undefined };
type BodyOf<O> = O extends { requestBody?: infer RB }
  ? [NonNullable<RB>] extends [never]
    ? never
    : NonNullable<RB> extends { content: { "application/json": infer B } }
      ? B
      : never
  : never;
type JsonOf<R> = R extends { content: { "application/json": infer B } } ? B : undefined;
type Responses<O> = O extends { responses: infer R } ? R : never;
/** The body of the operation's 2xx responses. */
export type ResponseOf<O> =
  | (200 extends keyof Responses<O> ? JsonOf<Responses<O>[200]> : never)
  | (201 extends keyof Responses<O> ? JsonOf<Responses<O>[201]> : never)
  | (204 extends keyof Responses<O> ? undefined : never);

export type RequestOptions<P extends keyof paths, M extends Method> = {
  signal?: AbortSignal;
  /** Sent as `Idempotency-Key` (design §6.5). */
  idempotencyKey?: string;
} & ([PathParams<Op<P, M>>] extends [never] ? { path?: undefined } : { path: PathParams<Op<P, M>> }) &
  ([QueryParams<Op<P, M>>] extends [never | undefined] ? { query?: undefined } : { query?: Loose<QueryParams<Op<P, M>>> }) &
  ([BodyOf<Op<P, M>>] extends [never] ? { body?: undefined } : { body: BodyOf<Op<P, M>> });

interface RawOptions {
  path?: Record<string, string> | undefined;
  query?: object | undefined;
  body?: unknown;
  signal?: AbortSignal | undefined;
  idempotencyKey?: string | undefined;
}

export interface ApiResult<T> {
  data: T;
  /** `Agora-World-Seq`: the world event sequence number the response reflects, if any. */
  seq: number | null;
}

/** An error answer of the API (RFC 9457 problem details, design §6.6), or a network failure. */
export class ApiError extends Error {
  readonly status: number;
  readonly code: string;
  readonly detail: string | undefined;
  readonly field: string | undefined;
  readonly requestId: string | undefined;

  constructor(status: number, code: string, detail?: string, field?: string, requestId?: string) {
    super(detail ?? code);
    this.name = "ApiError";
    this.status = status;
    this.code = code;
    this.detail = detail;
    this.field = field;
    this.requestId = requestId;
  }
}

/** Builds `/api/v1/…` from a path template, its parameters and a query (undefined values skipped). */
export function buildUrl(template: string, path?: Record<string, string | number>, query?: object): string {
  const p = template.replace(/\{([A-Za-z]+)\}/g, (_, name: string) => {
    const v = path?.[name];
    if (v === undefined) throw new Error(`missing path parameter ${name}`);
    return encodeURIComponent(String(v));
  });
  const qs = new URLSearchParams();
  for (const [k, v] of Object.entries(query ?? {})) {
    if (v !== undefined && v !== null) qs.append(k, String(v));
  }
  const s = qs.toString();
  return `${API_BASE}${p}${s ? `?${s}` : ""}`;
}

/** Seconds of a `Retry-After` header (delta-seconds or HTTP date), bounded to [0, max]. */
export function retryAfterSeconds(header: string | null, now: number, max: number): number {
  if (!header) return 1;
  const n = Number(header);
  const secs = Number.isFinite(n) ? n : (Date.parse(header) - now) / 1000;
  return Number.isFinite(secs) ? Math.min(max, Math.max(0, secs)) : 1;
}

export interface ClientConfig {
  fetch: typeof fetch;
  sleep: (ms: number) => Promise<void>;
  /** Retries of 429/503 before giving up. */
  retries: number;
  /** The longest `Retry-After` the client waits for. */
  maxRetryAfterSeconds: number;
}

export class ApiClient {
  private csrfToken: string | null = null;
  private accountId: string | null = null;
  private readonly unauthenticatedListeners = new Set<() => void>();
  private readonly sessionListeners = new Set<(s: Session) => void>();
  private readonly config: ClientConfig;

  constructor(config: Partial<ClientConfig> = {}) {
    this.config = {
      fetch: (...a) => globalThis.fetch(...a),
      sleep: (ms) => new Promise((r) => setTimeout(r, ms)),
      retries: 2,
      maxRetryAfterSeconds: 10,
      ...config,
    };
  }

  /** The CSRF token of the current session (kept in memory only) and its account, or null when logged out. */
  setCsrfToken(token: string | null, accountId: string | null = null): void {
    this.csrfToken = token;
    this.accountId = token ? accountId : null;
  }

  /** Called when a request answers 401 although a session was assumed. */
  onUnauthenticated(listener: () => void): () => void {
    this.unauthenticatedListeners.add(listener);
    return () => this.unauthenticatedListeners.delete(listener);
  }

  /** Called with the session the client read again after `403 csrf_failed`. */
  onSession(listener: (s: Session) => void): () => void {
    this.sessionListeners.add(listener);
    return () => this.sessionListeners.delete(listener);
  }

  /** Something outside the client (e.g. the event stream) found the assumed session gone. */
  reportUnauthenticated(): void {
    if (this.csrfToken) this.unauthenticatedListeners.forEach((l) => l());
  }

  get<P extends PathFor<"get">>(p: P, o: RequestOptions<P, "get">): Promise<ApiResult<ResponseOf<Op<P, "get">>>> {
    return this.request("GET", p, o as RawOptions);
  }
  post<P extends PathFor<"post">>(p: P, o: RequestOptions<P, "post">): Promise<ApiResult<ResponseOf<Op<P, "post">>>> {
    return this.request("POST", p, o as RawOptions);
  }
  patch<P extends PathFor<"patch">>(p: P, o: RequestOptions<P, "patch">): Promise<ApiResult<ResponseOf<Op<P, "patch">>>> {
    return this.request("PATCH", p, o as RawOptions);
  }
  delete<P extends PathFor<"delete">>(p: P, o: RequestOptions<P, "delete">): Promise<ApiResult<ResponseOf<Op<P, "delete">>>> {
    return this.request("DELETE", p, o as RawOptions);
  }

  private async request<T>(method: string, template: string, o: RawOptions): Promise<ApiResult<T>> {
    try {
      return await this.send<T>(method, template, o);
    } catch (e) {
      if (!(e instanceof ApiError && e.status === 403 && e.code === "csrf_failed" && method !== "GET" && this.csrfToken)) throw e;
      // the token is stale: read the session again and repeat the write once, but never on behalf
      // of another account than the one the page was showing
      const before = this.accountId;
      const s = (await this.send<Session>("GET", "/session", {})).data;
      this.setCsrfToken(s.csrfToken, s.account.id);
      this.sessionListeners.forEach((l) => l(s));
      if (before !== null && s.account.id !== before) throw e;
      return await this.send<T>(method, template, o);
    }
  }

  private async send<T>(method: string, template: string, o: RawOptions): Promise<ApiResult<T>> {
    const url = buildUrl(template, o.path, o.query);
    const headers: Record<string, string> = { Accept: "application/json" };
    if (o.body !== undefined) headers["Content-Type"] = "application/json";
    if (method !== "GET" && this.csrfToken) headers["X-CSRF-Token"] = this.csrfToken;
    if (o.idempotencyKey) headers["Idempotency-Key"] = o.idempotencyKey;
    const init: RequestInit = { method, headers, credentials: "same-origin", redirect: "error" };
    if (o.body !== undefined) init.body = JSON.stringify(o.body);
    if (o.signal) init.signal = o.signal;

    for (let attempt = 0; ; attempt++) {
      let res: Response;
      try {
        res = await this.config.fetch(url, init);
      } catch (e) {
        if (e instanceof DOMException && e.name === "AbortError") throw e;
        throw new ApiError(0, "network", e instanceof Error ? e.message : String(e));
      }
      // 429 means nothing was executed; 503 is retried only where repeating is harmless
      const retryable = res.status === 429 || (res.status === 503 && (method === "GET" || o.idempotencyKey));
      if (retryable && attempt < this.config.retries) {
        const secs = retryAfterSeconds(res.headers.get("Retry-After"), Date.now(), this.config.maxRetryAfterSeconds);
        await this.config.sleep(secs * 1000);
        continue;
      }
      const seqHeader = res.headers.get("Agora-World-Seq");
      const seq = seqHeader === null ? null : Number(seqHeader);
      if (res.ok) {
        const text = res.status === 204 ? "" : await res.text();
        return { data: (text ? JSON.parse(text) : undefined) as T, seq };
      }
      if (res.status === 401 && this.csrfToken) this.unauthenticatedListeners.forEach((l) => l());
      throw await toApiError(res);
    }
  }
}

async function toApiError(res: Response): Promise<ApiError> {
  try {
    const p = (await res.json()) as Partial<Record<"code" | "detail" | "field" | "requestId", unknown>>;
    const str = (v: unknown) => (typeof v === "string" ? v : undefined);
    return new ApiError(res.status, str(p.code) ?? `http_${res.status}`, str(p.detail), str(p.field), str(p.requestId));
  } catch {
    return new ApiError(res.status, `http_${res.status}`);
  }
}

/** The client the app uses. */
export const api = new ApiClient();

/** A fresh `Idempotency-Key` (design §6.5): 32 hex digits from the browser's CSPRNG. */
export function newIdempotencyKey(): string {
  const b = new Uint8Array(16);
  crypto.getRandomValues(b);
  return Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");
}
