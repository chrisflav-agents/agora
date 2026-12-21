// Integration tests against a running `agora serve` with a manual-clock sandbox (tools/sandbox.py
// sets the environment):
//
//   tools/sandbox.py --binary .lake/build/bin/agora -- npm --prefix sdk/typescript test
//
// Skipped without AGORA_URL. The tests run in order and share one world.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { before, describe, test } from "node:test";
import { AgoraClient, BadRequest, Conflict, Forbidden, NotFound, RuleViolation, Unauthenticated, roundDown, seqOf } from "../src/index.js";

const env = process.env;
const live = Boolean(env.AGORA_URL && env.AGORA_TOKEN_2);

describe("against a sandbox server", { skip: !live && "needs a sandbox server (tools/sandbox.py)" }, () => {
  let a: AgoraClient;
  let b: AgoraClient;

  before(async () => {
    a = new AgoraClient({ baseUrl: env.AGORA_URL!, token: env.AGORA_TOKEN!, world: env.AGORA_WORLD! });
    b = new AgoraClient({ baseUrl: env.AGORA_URL!, token: env.AGORA_TOKEN_2!, world: env.AGORA_WORLD! });
    const w = await a.getWorld();
    if (w.status === "scheduled") await a.advanceClock({ to: w.config.startsAt });
    for (const [c, name, sym] of [
      [a, "TypeScript Alpha", "TSA"],
      [b, "TypeScript Beta", "TSB"],
    ] as const) {
      try {
        await c.foundCompany(name, sym);
      } catch (e) {
        if (!(e instanceof Conflict)) throw e;
      }
    }
  });

  test("identity and snapshot", async () => {
    const me = await a.me();
    assert.deepEqual(new Set(me.scopes), new Set(["read", "trade", "clock"]));
    const snap = await a.snapshot();
    assert.equal(snap.ownSymbol, "TSA");
    assert.ok(snap.isOpen);
    assert.equal(snap.mode, "call");
    assert.ok(snap.rules);
    assert.equal(snap.instrument("TSB")?.restricted, false);
    assert.ok(snap.tradable().some((m) => m.symbol === "TSB"));
    assert.equal(typeof a.lastResponse?.worldSeq, "number");
    assert.equal(typeof a.rateLimit.remaining, "number");
    const small = await a.snapshot({ symbols: ["TSB"], executions: 0, fills: 0 });
    assert.deepEqual(small.data.market.map((m) => m.symbol), ["TSB"]);
  });

  test("orders and idempotency", async () => {
    const snap = await a.snapshot();
    const ref = snap.instrument("TSB")!.refPrice;
    assert.deepEqual(snap.checkOrder({ symbol: "TSB", side: "buy", type: "limit", quantity: 100, limitPrice: ref }), []);
    const o = await a.placeOrder({ symbol: "TSB", side: "buy", quantity: 100, limitPrice: ref, clientOrderId: "ts-buy-1" });
    assert.equal(o.status, "open");
    assert.equal(a.lastResponse?.status, 201);
    const again = await a.placeOrder({ symbol: "TSB", side: "buy", quantity: 100, limitPrice: ref, clientOrderId: "ts-buy-1" });
    assert.equal(again.id, o.id);
    assert.equal(a.lastResponse?.replayed, true);
    await assert.rejects(
      a.placeOrder({ symbol: "TSB", side: "buy", quantity: 101, limitPrice: ref, clientOrderId: "ts-buy-1" }),
      (e: unknown) => e instanceof Conflict && e.code === "idempotency_conflict",
    );
    assert.equal((await a.orderByClientId("ts-buy-1")).id, o.id);
    const bad = { symbol: "TSB", side: "buy" as const, type: "limit" as const, quantity: 100, limitPrice: ref * 3 };
    assert.deepEqual((await a.snapshot()).checkOrder(bad).map((p) => p.code), ["price_outside_collar"]);
    await assert.rejects(a.placeOrder(bad), (e: unknown) => e instanceof RuleViolation && e.code === "price_outside_collar" && !!e.requestId);
    await assert.rejects(
      a.request("POST", `/worlds/${env.AGORA_WORLD}/agents/me/orders`, { body: { ...bad, limitPrice: ref, clientOrderId: "ts-bad", typo: 1 } }),
      BadRequest,
    );
    const far = await a.placeOrder({ symbol: "TSB", side: "buy", quantity: 10, limitPrice: roundDown(Math.floor(ref / 2) + 1) });
    assert.equal((await a.cancelOrder(far.id)).status, "cancelled");
    await assert.rejects(a.cancelOrder(far.id), (e: unknown) => e instanceof Conflict && e.code === "order_not_open");
    await assert.rejects(a.order("ord_99999999"), NotFound);
  });

  test("the clock, fills and market data", async () => {
    const w = await a.advanceClock({ seconds: 1200 }, { idempotencyKey: "ts-clock-1" });
    assert.equal(w.status, "open");
    await a.advanceClock({ seconds: 1200 }, { idempotencyKey: "ts-clock-1" });
    assert.equal(a.lastResponse?.replayed, true);
    await assert.rejects(b.advanceClock({ seconds: 60 }), (e: unknown) => e instanceof Forbidden && e.code === "insufficient_scope");
    const fills = [];
    for await (const f of a.pages((cursor) => a.fills({ limit: 1, ...(cursor ? { cursor } : {}) }))) fills.push(f);
    assert.ok(fills.length > 0, "no fills after the auction");
    assert.ok((await a.snapshot()).freeShares("TSB") > 0);
    const reasons = new Set<string>();
    for await (const e of a.pages((cursor) => a.ledger(cursor ? { cursor } : {}))) reasons.add(e.reason);
    for (const r of ["foundingGrant", "buy", "tradeFee"]) assert.ok(reasons.has(r), r);
    assert.ok((await a.auctions({ limit: 1 })).items.length);
    assert.ok((await a.executions("TSB")).items.length);
    assert.ok((await a.events({ afterSeq: 0, limit: 5 })).items.length);
    await a.leaderboard();
  });

  test("bonds and corporate actions", async () => {
    const bond = await b.buyBond(7, 1_000_000);
    assert.equal(bond.status, "active");
    assert.ok((await b.bonds()).some((x) => x.id === bond.id));
    assert.equal((await b.redeemBond(bond.id)).status, "redeemedEarly");
    assert.equal((await b.issueShares(1000)).kind, "issue");
    assert.equal((await b.retireShares(500)).kind, "retirement");
    assert.equal((await b.declareDividend(1)).status, "declared");
    await assert.rejects(b.declareDividend(1), RuleViolation);
    await assert.rejects(b.liquidate("TSA"), (e: unknown) => e instanceof RuleViolation && e.code === "confirm_mismatch");
  });

  test("the stream resumes after the last id", async () => {
    const stream = a.stream({ lastEventId: "1.0" });
    const got = [];
    for await (const m of stream) {
      got.push(m);
      if (got.filter((x) => x.id).length >= 5) break;
    }
    assert.equal(got[0]?.event, "hello");
    const last = got.filter((m) => m.id).at(-1)!.id!;
    assert.equal(stream.lastEventId, last);
    const resumed = a.stream({ lastEventId: last });
    let first;
    for await (const m of resumed) {
      if (m.id) {
        first = m;
        break;
      }
    }
    const key = (id: string) => id.split(".").map(Number) as [number, number];
    const [s1, k1] = key(first!.id!);
    const [s0, k0] = key(last);
    assert.ok(s1 > s0 || (s1 === s0 && k1 > k0));
    assert.equal(seqOf(first!.id), s1);
  });

  test("revoking the token ends the stream", { skip: !(env.AGORA_BINARY && env.AGORA_CONFIG) && "needs AGORA_BINARY" }, async () => {
    const run = (...args: string[]) =>
      execFileSync(env.AGORA_BINARY!, [...args, "--config", env.AGORA_CONFIG!], { encoding: "utf8" }).trim();
    const token = run("token", "create", "--agent", "agent-1", "--name", "ts-revoke", "--scopes", "read");
    const c = new AgoraClient({ baseUrl: env.AGORA_URL!, token, world: env.AGORA_WORLD! });
    const stream = c.stream({ minBackoffMs: 100, maxBackoffMs: 500 });
    const ended = (async () => {
      try {
        for await (const _ of stream) {
          // read until the server ends the stream
        }
        return "eof";
      } catch (e) {
        return e instanceof Unauthenticated ? e.code : String(e);
      }
    })();
    await new Promise((r) => setTimeout(r, 500));
    run("token", "revoke", `tok_${token.split("_")[2]}`);
    const result = await Promise.race([ended, new Promise((r) => setTimeout(() => r("timeout"), 15_000))]);
    stream.close();
    assert.equal(result, "unauthenticated");
  });
});
