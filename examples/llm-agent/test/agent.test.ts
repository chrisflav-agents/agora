// The local validation of a model's decision (validate in src/agent.ts), without a server or model.
import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { DecisionSnapshot, type Snapshot } from "agora-sdk";
import { validate, type Decision } from "../src/agent.js";

function snap(over: Partial<Snapshot> = {}): DecisionSnapshot {
  const data = {
    seq: 10,
    world: {
      id: "sbx-x",
      status: "open",
      mode: "call",
      worldTime: "2027-01-04T00:05:00.000Z",
      dayLengthSeconds: 86400,
      endsAt: "2027-01-24T00:00:00.000Z",
      schedule: { nextAuction: null, nextValuationAt: null, nextDayAt: null },
    },
    company: { symbol: "MINE", treasury: 0, frozen: false },
    account: { cashCents: 1_000_000, reservedCashCents: 0, availableCashCents: 1_000_000, navCents: 1_000_000 },
    positions: [{ symbol: "ACME", quantity: 100, reservedQuantity: 0, markPrice: 1000, valuationPrice: 1000, valueCents: 100000 }],
    bonds: [],
    openOrders: [],
    recentFills: [],
    market: [
      { symbol: "ACME", refPrice: 1000, phase: "callAuction", restricted: false, stakeRoom: 500, crossHoldingRoom: 50000, outstanding: 100000 },
      { symbol: "BETA", refPrice: 1000, phase: "callAuction", restricted: false, stakeRoom: 500, crossHoldingRoom: 50000, outstanding: 100000 },
      { symbol: "MINE", refPrice: 1000, phase: "callAuction", restricted: false, stakeRoom: 0, crossHoldingRoom: 50000, outstanding: 100000 },
    ],
    bondRates: [
      { maturityDays: 1, rateBpsPerDay: 2 },
      { maturityDays: 7, rateBpsPerDay: 3 },
    ],
    fees: { tradeFeeBps: 100, issueFeeBps: 100, dividendTaxBps: 0, orderFeeCents: 0, earlyRedemptionPenaltyBps: 50 },
    limits: { openOrders: 0, maxOpenOrders: 100, rateLimitRemaining: 10, orderRateLimitRemaining: 10 },
    ...over,
  } as Snapshot;
  return new DecisionSnapshot(data, { orderCollarBps: 5000, maxOrderQty: 1_000_000, maxBonds: 2 });
}

const decide = (orders: Decision["orders"], extra: Partial<Decision> = {}): Decision => ({
  reasoning: "",
  cancel: [],
  orders,
  bond: null,
  ...extra,
});
const codes = (rejected: string[]) => rejected.map((r) => r.slice(r.indexOf(": ") + 2));

describe("validate", () => {
  test("two sells of the whole position: the second has no free shares", () => {
    const r = validate(snap(), decide([
      { symbol: "ACME", side: "sell", quantity: 100, limitPrice: 1000 },
      { symbol: "ACME", side: "sell", quantity: 100, limitPrice: 1000 },
    ]));
    assert.equal(r.ok.length, 1);
    assert.deepEqual(codes(r.rejected), ["insufficient_shares"]);
  });

  test("two buys of the same symbol share the stake room", () => {
    const r = validate(snap(), decide([
      { symbol: "BETA", side: "buy", quantity: 400, limitPrice: 1000 },
      { symbol: "BETA", side: "buy", quantity: 200, limitPrice: 1000 },
      { symbol: "BETA", side: "buy", quantity: 100, limitPrice: 1000 },
    ]));
    assert.equal(r.ok.length, 2);
    assert.deepEqual(codes(r.rejected), ["stake_limit"]);
  });

  test("two buys of the same symbol share the cross-holding room", () => {
    const s = snap();
    const data = { ...s.data, market: s.data.market.map((m) => (m.symbol === "BETA" ? { ...m, crossHoldingRoom: 450 } : m)) };
    const r = validate(new DecisionSnapshot(data, s.rules), decide([
      { symbol: "BETA", side: "buy", quantity: 400, limitPrice: 1000 },
      { symbol: "BETA", side: "buy", quantity: 100, limitPrice: 1000 },
    ]));
    assert.equal(r.ok.length, 1);
    assert.deepEqual(codes(r.rejected), ["cross_holding_limit"]);
  });

  test("the reserved cash includes the trade fee", () => {
    // 1 000 000 cents; 1 % fee: 495 × 1010 = 499 950 fits, a second 495 × 1010 does not
    const r = validate(snap(), decide([
      { symbol: "ACME", side: "buy", quantity: 495, limitPrice: 1000 },
      { symbol: "BETA", side: "buy", quantity: 495, limitPrice: 1000 },
    ]));
    assert.deepEqual(codes(r.rejected), []);
    const r2 = validate(snap(), decide([
      { symbol: "ACME", side: "buy", quantity: 495, limitPrice: 1000 },
      { symbol: "BETA", side: "buy", quantity: 496, limitPrice: 1000 },
    ]));
    assert.deepEqual(codes(r2.rejected), ["insufficient_cash"]);
  });

  test("a cancel releases the cancelled order's reservation", () => {
    const open = { id: "ord_a", symbol: "ACME", side: "sell", status: "open", quantity: 100, filledQuantity: 0, limitPrice: 1100 };
    const s = snap({
      openOrders: [open] as Snapshot["openOrders"],
      positions: [{ symbol: "ACME", quantity: 100, reservedQuantity: 100, markPrice: 1000, valuationPrice: 1000, valueCents: 100000 }],
      limits: { openOrders: 1, maxOpenOrders: 100, rateLimitRemaining: 10, orderRateLimitRemaining: 10 },
    } as Partial<Snapshot>);
    const order = { symbol: "ACME", side: "sell" as const, quantity: 100, limitPrice: 1000 };
    assert.deepEqual(codes(validate(s, decide([order])).rejected), ["insufficient_shares"]);
    assert.deepEqual(codes(validate(s, decide([order], { cancel: ["ord_a"] })).rejected), []);
  });

  test("bonds: maturity, minimum, cash after the orders, count", () => {
    const ok = validate(snap(), decide([], { bond: { maturityDays: 7, principalCents: 200_000 } }));
    assert.deepEqual(ok.bond, { maturityDays: 7, principalCents: 200_000 });
    assert.deepEqual(ok.rejected, []);
    const bad = (bond: Decision["bond"], orders: Decision["orders"] = [], s = snap()) => {
      const r = validate(s, decide(orders, { bond }), { minBondCents: 150_000 });
      assert.equal(r.bond, null);
      return codes(r.rejected)[0]?.split(" ")[0];
    };
    assert.equal(bad({ maturityDays: 28, principalCents: 200_000 }), "invalid_maturity");
    assert.equal(bad({ maturityDays: 1, principalCents: 100_000 }), "bond_too_small");
    assert.equal(bad({ maturityDays: 1, principalCents: 600_000 }, [{ symbol: "ACME", side: "buy", quantity: 495, limitPrice: 1000 }]), "insufficient_cash");
    const bond = { status: "active" } as Snapshot["bonds"][number];
    assert.equal(bad({ maturityDays: 1, principalCents: 200_000 }, [], snap({ bonds: [bond, bond] })), "too_many_bonds");
  });
});
