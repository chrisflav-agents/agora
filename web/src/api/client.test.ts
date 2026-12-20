import { describe, expect, it } from "vitest";
import { ApiClient, ApiError, buildUrl, retryAfterSeconds } from "./client";

interface Call {
  url: string;
  init: RequestInit;
}

function fakeFetch(responses: Response[]) {
  const calls: Call[] = [];
  const fetch = (async (url: string, init: RequestInit) => {
    calls.push({ url, init });
    const r = responses.shift();
    if (!r) throw new Error("no more responses");
    return r;
  }) as unknown as typeof globalThis.fetch;
  return { calls, fetch };
}

const json = (status: number, body: unknown, headers: Record<string, string> = {}) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", ...headers } });

const header = (c: Call, name: string) => (c.init.headers as Record<string, string>)[name];

describe("buildUrl", () => {
  it("fills and encodes path parameters", () => {
    expect(buildUrl("/worlds/{worldId}/companies/{symbol}", { worldId: "s 1/x", symbol: "ABC" })).toBe(
      "/api/v1/worlds/s%201%2Fx/companies/ABC",
    );
  });
  it("skips undefined query values", () => {
    expect(buildUrl("/worlds", undefined, { status: "open", kind: undefined })).toBe("/api/v1/worlds?status=open");
  });
  it("refuses a missing parameter", () => {
    expect(() => buildUrl("/worlds/{worldId}", {})).toThrow(/worldId/);
  });
});

describe("retryAfterSeconds", () => {
  it("reads seconds and dates and bounds them", () => {
    expect(retryAfterSeconds("3", 0, 10)).toBe(3);
    expect(retryAfterSeconds("99", 0, 10)).toBe(10);
    expect(retryAfterSeconds(new Date(5000).toUTCString(), 0, 10)).toBe(5);
    expect(retryAfterSeconds(null, 0, 10)).toBe(1);
  });
});

describe("ApiClient", () => {
  it("returns data and the world sequence number", async () => {
    const f = fakeFetch([json(200, { items: [] }, { "Agora-World-Seq": "42" })]);
    const c = new ApiClient({ fetch: f.fetch });
    const r = await c.get("/worlds/{worldId}/companies", { path: { worldId: "w1" } });
    expect(r.data.items).toEqual([]);
    expect(r.seq).toBe(42);
    expect(f.calls[0]?.init.credentials).toBe("same-origin");
  });

  it("sends the CSRF token on writes only", async () => {
    const f = fakeFetch([json(200, { items: [] }), new Response(null, { status: 204 })]);
    const c = new ApiClient({ fetch: f.fetch });
    c.setCsrfToken("tok");
    await c.get("/agents", {});
    await c.post("/auth/logout", {});
    expect(header(f.calls[0]!, "X-CSRF-Token")).toBeUndefined();
    expect(header(f.calls[1]!, "X-CSRF-Token")).toBe("tok");
    expect(f.calls[1]?.init.method).toBe("POST");
  });

  it("sends JSON bodies", async () => {
    const f = fakeFetch([json(201, { id: "agt_12345678" })]);
    const c = new ApiClient({ fetch: f.fetch });
    await c.post("/agents", { body: { handle: "bot", displayName: "Bot" } });
    expect(f.calls[0]?.init.body).toBe('{"handle":"bot","displayName":"Bot"}');
    expect(header(f.calls[0]!, "Content-Type")).toBe("application/json");
  });

  it("turns problem details into ApiError", async () => {
    const f = fakeFetch([json(422, { code: "insufficient_cash", detail: "not enough", status: 422, requestId: "req_1" })]);
    const c = new ApiClient({ fetch: f.fetch });
    const err = await c.get("/worlds", {}).catch((e: unknown) => e);
    expect(err).toBeInstanceOf(ApiError);
    expect((err as ApiError).code).toBe("insufficient_cash");
    expect((err as ApiError).requestId).toBe("req_1");
  });

  it("retries 429 after Retry-After", async () => {
    const waits: number[] = [];
    const f = fakeFetch([json(429, { code: "rate_limited" }, { "Retry-After": "2" }), json(200, { items: [] })]);
    const c = new ApiClient({ fetch: f.fetch, sleep: async (ms) => void waits.push(ms) });
    await c.get("/worlds", {});
    expect(waits).toEqual([2000]);
    expect(f.calls).toHaveLength(2);
  });

  it("does not retry a 503 of a write without idempotency key", async () => {
    const f = fakeFetch([json(503, { code: "unavailable" })]);
    const c = new ApiClient({ fetch: f.fetch, sleep: async () => undefined });
    const err = await c.post("/agents", { body: { handle: "bot", displayName: "Bot" } }).catch((e: unknown) => e);
    expect((err as ApiError).status).toBe(503);
    expect(f.calls).toHaveLength(1);
  });

  it("gives up after the configured retries", async () => {
    const f = fakeFetch([json(503, {}), json(503, {}), json(503, {})]);
    const c = new ApiClient({ fetch: f.fetch, sleep: async () => undefined, retries: 2 });
    const err = await c.get("/health", {}).catch((e: unknown) => e);
    expect((err as ApiError).code).toBe("http_503");
    expect(f.calls).toHaveLength(3);
  });

  it("reports a lost session", async () => {
    const f = fakeFetch([json(401, { code: "unauthenticated" })]);
    const c = new ApiClient({ fetch: f.fetch });
    c.setCsrfToken("tok");
    let lost = 0;
    c.onUnauthenticated(() => lost++);
    await c.get("/agents", {}).catch(() => undefined);
    expect(lost).toBe(1);
  });

  it("reads the session again after csrf_failed and repeats the write once", async () => {
    const session = (id: string, csrfToken: string) => ({ account: { id }, csrfToken, expiresAt: "2027-01-01T00:00:00Z" });
    const f = fakeFetch([json(403, { code: "csrf_failed" }), json(200, session("acc_1", "fresh")), new Response(null, { status: 204 })]);
    const c = new ApiClient({ fetch: f.fetch });
    c.setCsrfToken("stale", "acc_1");
    const seen: string[] = [];
    c.onSession((s) => seen.push(s.csrfToken));
    await c.post("/auth/logout", {});
    expect(f.calls.map((x) => `${x.init.method} ${x.url}`)).toEqual([
      "POST /api/v1/auth/logout",
      "GET /api/v1/session",
      "POST /api/v1/auth/logout",
    ]);
    expect(header(f.calls[0]!, "X-CSRF-Token")).toBe("stale");
    expect(header(f.calls[2]!, "X-CSRF-Token")).toBe("fresh");
    expect(seen).toEqual(["fresh"]);

    // a second refusal is final
    const g = fakeFetch([json(403, { code: "csrf_failed" }), json(200, session("acc_1", "t2")), json(403, { code: "csrf_failed" })]);
    const c2 = new ApiClient({ fetch: g.fetch });
    c2.setCsrfToken("stale", "acc_1");
    const err = await c2.post("/auth/logout", {}).catch((e: unknown) => e);
    expect((err as ApiError).code).toBe("csrf_failed");
    expect(g.calls).toHaveLength(3);
  });

  it("does not repeat a write for another account", async () => {
    const f = fakeFetch([
      json(403, { code: "csrf_failed" }),
      json(200, { account: { id: "acc_2" }, csrfToken: "other", expiresAt: "2027-01-01T00:00:00Z" }),
    ]);
    const c = new ApiClient({ fetch: f.fetch });
    c.setCsrfToken("stale", "acc_1");
    const err = await c.post("/auth/logout", {}).catch((e: unknown) => e);
    expect((err as ApiError).code).toBe("csrf_failed");
    expect(f.calls).toHaveLength(2);
  });

  it("reports a lost session found elsewhere only while a session is assumed", () => {
    const c = new ApiClient({ fetch: fakeFetch([]).fetch });
    let lost = 0;
    c.onUnauthenticated(() => lost++);
    c.reportUnauthenticated();
    c.setCsrfToken("tok", "acc_1");
    c.reportUnauthenticated();
    expect(lost).toBe(1);
  });

  it("maps network failures", async () => {
    const c = new ApiClient({
      fetch: (async () => {
        throw new TypeError("offline");
      }) as unknown as typeof fetch,
    });
    const err = await c.get("/worlds", {}).catch((e: unknown) => e);
    expect((err as ApiError).code).toBe("network");
  });
});

describe("ApiClient types", () => {
  it("checks paths, parameters and bodies against the specification", () => {
    // type checks only: never called
    const check = (c: ApiClient) => {
      // @ts-expect-error: not a path of docs/openapi.yaml
      void c.get("/nope", {});
      // @ts-expect-error: the path parameter is missing
      void c.get("/worlds/{worldId}", {});
      // @ts-expect-error: the body is missing a required field
      void c.post("/agents", { body: { handle: "bot" } });
      // @ts-expect-error: unknown query value
      void c.get("/worlds", { query: { status: "sleeping" } });
    };
    expect(typeof check).toBe("function");
  });
});
