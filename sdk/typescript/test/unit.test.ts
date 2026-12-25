// Unit tests without an agora server: the price grid, the order checks, retries, rate-limit
// handling and the event stream against a small scripted HTTP server.
import assert from "node:assert/strict";
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import type { AddressInfo } from "node:net";
import { after, before, describe, test } from "node:test";
import {
  AgoraClient,
  DecisionSnapshot,
  RateLimited,
  RuleViolation,
  TransportError,
  Unauthenticated,
  checkOrder,
  roundDown,
  roundUp,
  tick,
  type Snapshot,
} from "../src/index.js";

type Step = (req: IncomingMessage, res: ServerResponse, body: string) => void;

class Fake {
  script: Step[] = [];
  requests: { method: string; url: string; headers: IncomingMessage["headers"]; body: string }[] = [];
  server: Server;
  url = "";
  constructor() {
    this.server = createServer((req, res) => {
      let body = "";
      req.on("data", (c: Buffer) => (body += c.toString()));
      req.on("end", () => {
        this.requests.push({ method: req.method ?? "", url: req.url ?? "", headers: req.headers, body });
        const step = this.script.shift() ?? ((_q, r) => reply(r, 500, { code: "internal" }));
        step(req, res, body);
      });
    });
  }
  async start() {
    await new Promise<void>((r) => this.server.listen(0, "127.0.0.1", r));
    this.url = `http://127.0.0.1:${(this.server.address() as AddressInfo).port}`;
  }
  async stop() {
    this.server.closeAllConnections();
    await new Promise((r) => this.server.close(r));
  }
}

function reply(res: ServerResponse, status: number, obj: unknown, headers: Record<string, string> = {}) {
  const data = JSON.stringify(obj);
  res.writeHead(status, {
    "Content-Type": status < 400 ? "application/json" : "application/problem+json",
    "Content-Length": Buffer.byteLength(data),
    "RateLimit-Limit": "30",
    "RateLimit-Remaining": "7",
    "RateLimit-Reset": "2",
    ...headers,
  });
  res.end(data);
}

const problem = (status: number, code: string) => ({
  type: `https://agora.invalid/errors/${code}`,
  title: code,
  status,
  code,
  requestId: "req_1",
  detail: `${code} happened`,
});
const drop: Step = (req) => req.socket.destroy();
const ORDER = { id: "ord_aaaaaaaa", status: "open" };

describe("price grid", () => {
  test("ticks and rounding", () => {
    assert.deepEqual([tick(1), tick(9999), tick(10000), tick(99995), tick(100000)], [1, 1, 5, 5, 10]);
    assert.equal(roundDown(10004), 10000);
    assert.equal(roundUp(10001), 10005);
    assert.equal(roundUp(99996), 100000);
    assert.equal(roundDown(100009), 100000);
  });
});

function snap(over: Partial<Snapshot> = {}): Snapshot {
  return {
    seq: 10,
    world: {
      id: "sbx-x",
      status: "open",
      mode: "call",
      worldTime: "2027-01-04T00:05:00.000Z",
      dayLengthSeconds: 86400,
      endsAt: "2027-01-24T00:00:00.000Z",
      schedule: {
        nextAuction: {
          kind: "call",
          scheduledAt: "2027-01-04T00:10:00.000Z",
          randomEndSeconds: 30,
          cancelLockAt: "2027-01-04T00:09:00.000Z",
        },
        nextValuationAt: null,
        nextDayAt: null,
      },
    },
    company: { symbol: "MINE", treasury: 0, frozen: false } as Snapshot["company"],
    account: { cashCents: 100000, reservedCashCents: 0, availableCashCents: 100000, navCents: 100000 },
    positions: [{ symbol: "ACME", quantity: 50, reservedQuantity: 20, markPrice: 1000, valuationPrice: 1000, valueCents: 50000 }],
    bonds: [],
    openOrders: [],
    recentFills: [],
    market: [
      { symbol: "ACME", refPrice: 1000, phase: "callAuction", restricted: false, stakeRoom: 500, outstanding: 100000 },
      { symbol: "MINE", refPrice: 1000, phase: "callAuction", restricted: false, stakeRoom: 0, outstanding: 100000 },
    ] as Snapshot["market"],
    bondRates: [],
    fees: { tradeFeeBps: 10, issueFeeBps: 100, dividendTaxBps: 0, orderFeeCents: 0, earlyRedemptionPenaltyBps: 50 },
    limits: { openOrders: 0, maxOpenOrders: 100, rateLimitRemaining: 10, orderRateLimitRemaining: 10 },
    ...over,
  };
}

describe("checkOrder", () => {
  const rules = { orderCollarBps: 5000, maxOrderQty: 1000000, marketProtectionBps: 500 };
  const codes = (o: Parameters<typeof checkOrder>[1], s = snap()) => checkOrder(s, o, rules).map((p) => p.code);
  test("acceptable orders", () => {
    assert.deepEqual(codes({ symbol: "ACME", side: "buy", type: "limit", quantity: 99, limitPrice: 1000 }), []);
    assert.deepEqual(codes({ symbol: "ACME", side: "sell", type: "limit", quantity: 30, limitPrice: 1001 }), []);
  });
  test("problems", () => {
    assert.deepEqual(codes({ symbol: "ACME", side: "buy", type: "limit", quantity: 100, limitPrice: 1000 }), ["insufficient_cash"]);
    assert.deepEqual(codes({ symbol: "ACME", side: "sell", type: "limit", quantity: 31, limitPrice: 1000 }), ["insufficient_shares"]);
    assert.deepEqual(codes({ symbol: "ACME", side: "buy", type: "limit", quantity: 1, limitPrice: 1600 }), ["price_outside_collar"]);
    assert.deepEqual(codes({ symbol: "NOPE", side: "buy", type: "limit", quantity: 1, limitPrice: 1000 }), ["symbol_not_listed"]);
    assert.ok(codes({ symbol: "ACME", side: "buy", type: "limit", quantity: 1, limitPrice: 10001 }).includes("invalid_tick"));
    const s = snap({ openOrders: [{ symbol: "ACME", side: "sell", status: "open", quantity: 20, filledQuantity: 0 }] as Snapshot["openOrders"] });
    assert.deepEqual(codes({ symbol: "ACME", side: "buy", type: "limit", quantity: 1, limitPrice: 1000 }, s), ["two_sided_orders"]);
    const full = snap({
      market: [
        { symbol: "ACME", refPrice: 1000, phase: "callAuction", restricted: false, stakeRoom: 500, crossHoldingRoom: 40, outstanding: 100000 },
      ] as Snapshot["market"],
    });
    assert.deepEqual(codes({ symbol: "ACME", side: "buy", type: "limit", quantity: 41, limitPrice: 1000 }, full), ["cross_holding_limit"]);
    assert.deepEqual(codes({ symbol: "ACME", side: "buy", type: "limit", quantity: 40, limitPrice: 1000 }, full), []);
  });
  test("the snapshot helper", () => {
    const d = new DecisionSnapshot(snap(), rules);
    assert.equal(d.ownSymbol, "MINE");
    assert.equal(d.freeShares("ACME"), 30);
    assert.deepEqual(d.tradable().map((m) => m.symbol), ["ACME"]);
    assert.equal(d.cancelLocked(), false);
    assert.equal(d.secondsUntilNextAuction(), 300);
    assert.match(d.toPrompt(), /"symbol":"ACME"/);
  });
});

describe("retries", () => {
  const fake = new Fake();
  let sleeps: number[] = [];
  let client: AgoraClient;
  before(() => fake.start());
  after(() => fake.stop());
  const fresh = (retry = {}) => {
    sleeps = [];
    fake.requests = [];
    client = new AgoraClient({
      baseUrl: fake.url,
      token: "agora_tok_x_y",
      world: "sbx-x",
      timeoutMs: 2000,
      retry,
      sleep: async (ms) => void sleeps.push(ms),
    });
  };

  test("429 waits Retry-After and resends the same order", async () => {
    fresh();
    fake.script = [(_q, r) => reply(r, 429, problem(429, "rate_limited"), { "Retry-After": "3" }), (_q, r) => reply(r, 201, ORDER)];
    const o = await client.placeOrder({ symbol: "ACME", side: "buy", quantity: 1, limitPrice: 1000 });
    assert.equal(o.id, ORDER.id);
    assert.deepEqual(sleeps, [3000]);
    assert.equal(client.rateLimit.remaining, 7);
    const ids = fake.requests.map((r) => JSON.parse(r.body).clientOrderId);
    assert.equal(ids[0], ids[1]);
  });

  test("a Retry-After longer than allowed throws RateLimited", async () => {
    fresh({ maxRetryAfterSeconds: 5 });
    fake.script = [(_q, r) => reply(r, 429, problem(429, "rate_limited"), { "Retry-After": "60" })];
    await assert.rejects(client.me(), (e: unknown) => e instanceof RateLimited && e.retryAfter === 60 && e.code === "rate_limited");
  });

  test("a lost answer resends the order with the same clientOrderId", async () => {
    fresh();
    fake.script = [drop, (_q, r) => reply(r, 200, ORDER, { "Idempotent-Replayed": "true" })];
    const o = await client.placeOrder({ symbol: "ACME", side: "buy", quantity: 1, limitPrice: 1000, clientOrderId: "mine-1" });
    assert.equal(o.id, ORDER.id);
    assert.equal(client.lastResponse?.replayed, true);
    assert.deepEqual(fake.requests.map((r) => JSON.parse(r.body).clientOrderId), ["mine-1", "mine-1"]);
  });

  test("writes carry idempotency keys", async () => {
    fresh();
    fake.script = [(_q, r) => reply(r, 503, problem(503, "unavailable")), (_q, r) => reply(r, 201, { id: "bnd_aaaaaaaa" })];
    await client.buyBond(7, 100000);
    const keys = fake.requests.map((r) => r.headers["idempotency-key"]);
    assert.ok(keys[0] && keys[0] === keys[1]);
  });

  test("no resend without idempotency", async () => {
    fresh();
    fake.script = [drop];
    await assert.rejects(client.request("POST", "/x", { body: { a: 1 }, idempotent: false }), TransportError);
    assert.equal(fake.requests.length, 1);
  });

  test("errors carry the problem", async () => {
    fresh();
    fake.script = [(_q, r) => reply(r, 422, { ...problem(422, "insufficient_cash"), field: "quantity" })];
    await assert.rejects(client.placeOrder({ symbol: "ACME", side: "buy", quantity: 1, limitPrice: 1000 }), (e: unknown) => {
      assert.ok(e instanceof RuleViolation);
      assert.deepEqual([e.status, e.code, e.field, e.requestId], [422, "insufficient_cash", "quantity", "req_1"]);
      assert.match(e.message, /insufficient_cash happened/);
      return true;
    });
  });
});

describe("event stream", () => {
  const fake = new Fake();
  before(() => fake.start());
  after(() => fake.stop());
  const sse =
    (messages: [string | null, string, unknown][]): Step =>
    (_q, res) => {
      res.writeHead(200, { "Content-Type": "text/event-stream", Connection: "close" });
      res.write(": keep-alive\n\n");
      for (const [id, ev, data] of messages) res.write(`${id ? `id: ${id}\n` : ""}event: ${ev}\ndata: ${JSON.stringify(data)}\n\n`);
      res.end();
    };

  test("resumes with Last-Event-ID and stops on 401", async () => {
    fake.requests = [];
    fake.script = [
      sse([[null, "hello", { type: "hello" }], ["5.0", "order", { type: "order" }], ["5.1", "fill", { type: "fill" }]]),
      sse([[null, "hello", { type: "hello" }], ["6.0", "ledger", { type: "ledger" }]]),
      (_q, r) => reply(r, 401, problem(401, "unauthenticated")),
    ];
    const client = new AgoraClient({ baseUrl: fake.url, token: "agora_tok_x_y", world: "sbx-x" });
    const stream = client.stream({ minBackoffMs: 10, maxBackoffMs: 50 });
    const got: [string | null, string][] = [];
    await assert.rejects(
      (async () => {
        for await (const m of stream) got.push([m.id, m.event]);
      })(),
      Unauthenticated,
    );
    assert.deepEqual(got, [[null, "hello"], ["5.0", "order"], ["5.1", "fill"], [null, "hello"], ["6.0", "ledger"]]);
    assert.deepEqual(fake.requests.map((r) => r.headers["last-event-id"]), [undefined, "5.1", "6.0"]);
    assert.equal(stream.lastEventId, "6.0");
  });

  test("close() ends a waiting stream", async () => {
    fake.script = [
      (_q, res) => {
        res.writeHead(200, { "Content-Type": "text/event-stream" });
        res.write("event: hello\ndata: {}\n\n");
      },
    ];
    const client = new AgoraClient({ baseUrl: fake.url, world: "sbx-x" });
    const stream = client.stream();
    const t0 = Date.now();
    const events: string[] = [];
    for await (const m of stream) {
      events.push(m.event);
      setTimeout(() => stream.close(), 100);
    }
    assert.deepEqual(events, ["hello"]);
    assert.ok(Date.now() - t0 < 2000);
  });

  test("reconnect: false also ends on 429", async () => {
    fake.requests = [];
    fake.script = [(_q, r) => reply(r, 429, problem(429, "rate_limited"), { "Retry-After": "1" })];
    const client = new AgoraClient({ baseUrl: fake.url, world: "sbx-x" });
    await assert.rejects(
      (async () => {
        for await (const _ of client.stream({ reconnect: false }));
      })(),
      RateLimited,
    );
    assert.equal(fake.requests.length, 1);
  });
});

describe("the client", () => {
  const fake = new Fake();
  before(() => fake.start());
  after(() => fake.stop());

  test("console.log and JSON do not show the token", async () => {
    const client = new AgoraClient({ baseUrl: "http://127.0.0.1:9", token: "agora_tok_secret_value", world: "sbx-x" });
    const { inspect } = await import("node:util");
    assert.equal(client.token, "agora_tok_secret_value");
    assert.doesNotMatch(inspect(client, { depth: 10, showHidden: true }), /secret_value/);
    assert.doesNotMatch(JSON.stringify(client), /secret_value/);
    assert.doesNotMatch(inspect(client.stream(), { depth: 10, showHidden: true }), /secret_value/);
  });

  test("path parameters stay in their segment", async () => {
    const client = new AgoraClient({ baseUrl: fake.url, world: "sbx-x", retry: { maxAttempts: 1 } });
    const paths: string[] = [];
    for (const call of [() => client.order("../../health"), () => client.company("x/../..")]) {
      fake.requests = [];
      fake.script = [(_q, r) => reply(r, 200, { id: "x" })];
      await call();
      paths.push(fake.requests[0]!.url);
    }
    assert.deepEqual(paths, [
      "/api/v1/worlds/sbx-x/agents/me/orders/..%2F..%2Fhealth",
      "/api/v1/worlds/sbx-x/companies/x%2F..%2F..",
    ]);
    await assert.rejects(client.order(".."), /not a valid path parameter/);
    await assert.rejects(client.company("."), /not a valid path parameter/);
  });
});
