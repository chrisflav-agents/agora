// The world event stream (docs/design.md §6.9), read with `fetch` rather than `EventSource` so
// that a reconnect can send `Last-Event-ID` itself, after any failure, with backoff. The session
// cookie authenticates it (same-origin); messages are handed out in order.

import { API_BASE } from "./client";

export interface SseMessage {
  id: string | null;
  event: string;
  data: string;
}

/** An incremental parser of `text/event-stream` (the WHATWG rules, without `retry`). */
export class SseParser {
  private buffer = "";
  private data: string[] = [];
  private event = "";
  private id: string | null = null;
  private sawCr = false;

  /** Feeds a chunk of text; returns the messages it completes. */
  push(chunk: string): SseMessage[] {
    const out: SseMessage[] = [];
    let text = chunk;
    // a CR at the end of the previous chunk may be the first half of CRLF
    if (this.sawCr && text.startsWith("\n")) text = text.slice(1);
    this.sawCr = false;
    this.buffer += text;
    for (;;) {
      const m = /\r\n|\r|\n/.exec(this.buffer);
      if (!m) break;
      if (m[0] === "\r" && m.index === this.buffer.length - 1) this.sawCr = true;
      const line = this.buffer.slice(0, m.index);
      this.buffer = this.buffer.slice(m.index + m[0].length);
      const msg = this.line(line);
      if (msg) out.push(msg);
    }
    return out;
  }

  private line(line: string): SseMessage | null {
    if (line === "") {
      if (this.data.length === 0) {
        this.event = "";
        return null;
      }
      const msg = { id: this.id, event: this.event || "message", data: this.data.join("\n") };
      this.data = [];
      this.event = "";
      this.id = null;
      return msg;
    }
    if (line.startsWith(":")) return null; // comment (the server's keep-alive)
    const colon = line.indexOf(":");
    const field = colon < 0 ? line : line.slice(0, colon);
    let value = colon < 0 ? "" : line.slice(colon + 1);
    if (value.startsWith(" ")) value = value.slice(1);
    if (field === "data") this.data.push(value);
    else if (field === "event") this.event = value;
    else if (field === "id" && !value.includes("\0")) this.id = value;
    return null;
  }
}

export type StreamStatus = "connecting" | "live" | "reconnecting" | "failed";

export interface StreamOptions {
  worldId: string;
  /** With an owner session: the owner's agent whose private events to include. */
  agentId?: string | undefined;
  onMessage: (type: string, data: unknown) => void;
  onStatus?: (status: StreamStatus) => void;
  /** Messages may have been missed (a reconnect without a position to resume from). */
  onGap?: () => void;
  /** The stream answered 401: the session (or token) it was opened with has ended. */
  onUnauthenticated?: () => void;
  fetch?: typeof fetch;
  sleep?: (ms: number, signal: AbortSignal) => Promise<void>;
  /** Abort a connection that has been silent this long (the server writes every second). */
  idleTimeoutMs?: number;
}

/** The delay before the `attempt`-th reconnect: 1 s doubling to 30 s, with up to 25 % jitter. */
export function backoffMs(attempt: number, random: () => number = Math.random): number {
  const base = Math.min(30_000, 1000 * 2 ** Math.min(attempt, 5));
  return Math.round(base * (1 - 0.25 * random()));
}

const defaultSleep = (ms: number, signal: AbortSignal) =>
  new Promise<void>((resolve) => {
    const t = setTimeout(resolve, ms);
    signal.addEventListener("abort", () => {
      clearTimeout(t);
      resolve();
    });
  });

/** Opens the stream and keeps it open until the returned function is called. */
export function openWorldStream(o: StreamOptions): () => void {
  const stop = new AbortController();
  const fetchFn = o.fetch ?? ((...a: Parameters<typeof fetch>) => globalThis.fetch(...a));
  const sleep = o.sleep ?? defaultSleep;
  const idleTimeout = o.idleTimeoutMs ?? 45_000;
  const qs = o.agentId ? `?agentId=${encodeURIComponent(o.agentId)}` : "";
  const url = `${API_BASE}/worlds/${encodeURIComponent(o.worldId)}/stream${qs}`;
  let lastId: string | null = null;

  const run = async () => {
    let attempt = 0;
    let connectedBefore = false;
    while (!stop.signal.aborted) {
      o.onStatus?.(connectedBefore ? "reconnecting" : "connecting");
      const conn = new AbortController();
      const abortConn = () => conn.abort();
      stop.signal.addEventListener("abort", abortConn);
      let idle: ReturnType<typeof setTimeout> | undefined;
      const touch = () => {
        clearTimeout(idle);
        idle = setTimeout(abortConn, idleTimeout);
      };
      let wait: number | null = null;
      try {
        const headers: Record<string, string> = { Accept: "text/event-stream" };
        if (lastId) headers["Last-Event-ID"] = lastId;
        touch();
        const res = await fetchFn(url, { headers, credentials: "same-origin", signal: conn.signal, cache: "no-store" });
        if (res.status === 404 || res.status === 401 || res.status === 400) {
          o.onStatus?.("failed");
          if (res.status === 401) o.onUnauthenticated?.();
          return;
        }
        if (!res.ok || !res.body) {
          const ra = Number(res.headers.get("Retry-After"));
          wait = Number.isFinite(ra) && ra > 0 ? Math.min(ra, 60) * 1000 : null;
          throw new Error(`stream answered ${res.status}`);
        }
        // without a position to resume from, whatever happened while disconnected is lost
        if (connectedBefore && !lastId) o.onGap?.();
        connectedBefore = true;
        attempt = 0;
        o.onStatus?.("live");
        const parser = new SseParser();
        const reader = res.body.pipeThrough(new TextDecoderStream()).getReader();
        for (;;) {
          const { value, done } = await reader.read();
          if (done) break;
          touch();
          for (const m of parser.push(value)) {
            if (m.id) lastId = m.id;
            let data: unknown;
            try {
              data = JSON.parse(m.data);
            } catch {
              continue;
            }
            o.onMessage(m.event, data);
          }
        }
      } catch {
        // reconnect below
      } finally {
        clearTimeout(idle);
        stop.signal.removeEventListener("abort", abortConn);
      }
      if (stop.signal.aborted) return;
      o.onStatus?.("reconnecting");
      await sleep(wait ?? backoffMs(attempt++), stop.signal);
    }
  };
  void run();
  return () => stop.abort();
}
