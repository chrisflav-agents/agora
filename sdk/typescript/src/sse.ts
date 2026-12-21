// The event-stream helper (docs/design.md §6.9). `EventStream` reads
// `GET /worlds/{worldId}/stream` and yields its messages. When the connection drops it reconnects
// with `Last-Event-ID` (the last id it saw), waiting with exponential backoff and jitter; the
// server then replays what was missed or sends `resync` (re-read state over REST). A `401` (token
// revoked or expired) ends the stream with `Unauthenticated`, a `404` with `NotFound`; a `429`
// waits `Retry-After`.
//
//   for await (const msg of client.stream({ types: ["auction.cleared", "fill"] })) { … }

import { RateLimited, TransportError, errorFor } from "./errors.js";
import type { StreamEvent } from "./schema.js";

/** `value` as one percent-encoded path segment. `.` and `..` are refused: URL parsing (also
 * of `%2E%2E`) would turn them into a step up the path. */
export function pathSegment(value: string): string {
  if (value === "." || value === ".." || value === "") throw new Error(`not a valid path parameter: ${JSON.stringify(value)}`);
  return encodeURIComponent(value);
}

export interface StreamMessage {
  /** `<seq>.<k>`; null for derived messages (`hello`, `heartbeat`, `book`, `resync`). */
  id: string | null;
  /** The message type (equals `data.type`). */
  event: string;
  data: StreamEvent;
}

export interface StreamOptions {
  /** Restrict the message types (`?types=`). */
  types?: string[];
  /** Resume after this id. */
  lastEventId?: string;
  /** Reconnect when the connection ends (default true). */
  reconnect?: boolean;
  minBackoffMs?: number;
  maxBackoffMs?: number;
  /** Give up after this many reconnects without a message in between (default: never). */
  maxReconnects?: number;
  /** End the stream when this signal aborts. */
  signal?: AbortSignal;
}

interface Conn {
  baseUrl: string;
  token: string | undefined;
  userAgent: string;
  fetch: typeof fetch;
}

/** The sequence number of a message id (`"12.3"` → 12). */
export function seqOf(id: string | null): number | null {
  return id ? Number(id.split(".")[0]) : null;
}

export class EventStream implements AsyncIterable<StreamMessage> {
  /** The id of the last message received; sent as `Last-Event-ID` on reconnect. */
  lastEventId: string | undefined;
  /** Number of connections made so far. */
  connections = 0;
  private readonly abort = new AbortController();
  private readonly opts: StreamOptions;

  // private, so `console.log(stream)` does not show the token
  readonly #conn: Conn;

  constructor(
    conn: Conn,
    readonly world: string,
    opts: StreamOptions = {},
  ) {
    this.#conn = conn;
    this.opts = opts;
    this.lastEventId = opts.lastEventId;
    opts.signal?.addEventListener("abort", () => this.close(), { once: true });
  }

  close(): void {
    this.abort.abort();
  }

  get closed(): boolean {
    return this.abort.signal.aborted;
  }

  private backoff(failures: number): number {
    const min = this.opts.minBackoffMs ?? 500;
    const max = this.opts.maxBackoffMs ?? 30_000;
    const base = Math.min(max, min * 2 ** Math.min(failures, 16));
    return base / 2 + (Math.random() * base) / 2;
  }

  private wait(ms: number): Promise<void> {
    return new Promise((resolve) => {
      if (this.closed) return resolve();
      const t = setTimeout(resolve, ms);
      this.abort.signal.addEventListener(
        "abort",
        () => {
          clearTimeout(t);
          resolve();
        },
        { once: true },
      );
    });
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<StreamMessage> {
    let failures = 0;
    const reconnect = this.opts.reconnect ?? true;
    const exhausted = () => this.opts.maxReconnects !== undefined && failures > this.opts.maxReconnects;
    while (!this.closed) {
      let res: Response;
      try {
        res = await this.connect();
      } catch (e) {
        if (this.closed) return;
        if (e instanceof RateLimited && reconnect && !exhausted()) {
          failures++;
          await this.wait(e.retryAfter !== undefined ? e.retryAfter * 1000 : this.backoff(failures));
          continue;
        }
        if (e instanceof TransportError && reconnect && !exhausted()) {
          failures++;
          await this.wait(this.backoff(failures));
          continue;
        }
        throw e;
      }
      let gotAny = false;
      try {
        for await (const msg of this.read(res)) {
          gotAny = true;
          if (msg.id) this.lastEventId = msg.id;
          yield msg;
        }
      } catch {
        // the connection broke: reconnect below
      }
      if (this.closed || !reconnect) return;
      failures = gotAny ? 0 : failures + 1;
      if (exhausted()) return;
      await this.wait(this.backoff(failures));
    }
  }

  private async connect(): Promise<Response> {
    let path = `/api/v1/worlds/${pathSegment(this.world)}/stream`;
    if (this.opts.types?.length) path += `?types=${encodeURIComponent(this.opts.types.join(","))}`;
    const headers: Record<string, string> = { Accept: "text/event-stream", "User-Agent": this.#conn.userAgent };
    if (this.#conn.token) headers.Authorization = `Bearer ${this.#conn.token}`;
    if (this.lastEventId) headers["Last-Event-ID"] = this.lastEventId;
    this.connections++;
    let res: Response;
    try {
      res = await this.#conn.fetch(this.#conn.baseUrl + path, { headers, signal: this.abort.signal });
    } catch (e) {
      throw new TransportError(`event stream: ${(e as Error).message}`, { cause: e });
    }
    if (res.status !== 200 || !res.body) {
      const text = await res.text().catch(() => "");
      let problem: unknown;
      try {
        problem = JSON.parse(text);
      } catch {
        problem = undefined;
      }
      const retryAfterHeader = res.headers.get("Retry-After");
      const retryAfter = retryAfterHeader && Number.isFinite(Number(retryAfterHeader)) ? Number(retryAfterHeader) : undefined;
      const err = errorFor(res.status, problem, { method: "GET", path, retryAfter });
      if (res.status >= 500) throw new TransportError(err.message, { cause: err });
      throw err;
    }
    return res;
  }

  private async *read(res: Response): AsyncGenerator<StreamMessage> {
    const reader = res.body!.pipeThrough(new TextDecoderStream()).getReader();
    let buf = "";
    let id: string | null = null;
    let event = "";
    let data: string[] = [];
    try {
      for (;;) {
        const { value, done } = await reader.read();
        if (done) return;
        buf += value;
        let nl: number;
        while ((nl = buf.indexOf("\n")) >= 0) {
          const line = buf.slice(0, nl).replace(/\r$/, "");
          buf = buf.slice(nl + 1);
          if (line === "") {
            if (data.length || event) {
              const text = data.join("\n");
              let parsed: unknown = text;
              try {
                parsed = text ? JSON.parse(text) : null;
              } catch {
                // not JSON: hand the text on
              }
              yield { id, event: event || "message", data: parsed as StreamEvent };
            }
            id = null;
            event = "";
            data = [];
            continue;
          }
          if (line.startsWith(":")) continue;
          const colon = line.indexOf(":");
          const key = colon < 0 ? line : line.slice(0, colon);
          let v = colon < 0 ? "" : line.slice(colon + 1);
          if (v.startsWith(" ")) v = v.slice(1);
          if (key === "data") data.push(v);
          else if (key === "id") id = v;
          else if (key === "event") event = v;
        }
      }
    } finally {
      reader.cancel().catch(() => {});
    }
  }
}
