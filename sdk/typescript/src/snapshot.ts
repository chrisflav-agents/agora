// The decision-snapshot helper (docs/design.md §6.4): the questions an agent asks on every
// decision — what can I trade, what do I hold, when is the next auction, may I still cancel,
// would this order pass — and a compact form for a language model's prompt.

import { checkOrder, type OrderIntent, type OrderProblem } from "./rules.js";
import type { Order, Position, RulesConfig, Snapshot, SnapshotInstrument } from "./schema.js";

export class DecisionSnapshot {
  constructor(
    readonly data: Snapshot,
    /** The world's `config.rules`, if known (enables the collar and size checks). */
    readonly rules?: RulesConfig,
  ) {}

  get seq(): number {
    return this.data.seq;
  }
  get worldTime(): Date {
    return new Date(this.data.world.worldTime);
  }
  get isOpen(): boolean {
    return this.data.world.status === "open";
  }
  /** `call` or `continuous` (design §4.6, §4.7). */
  get mode(): Snapshot["world"]["mode"] {
    return this.data.world.mode;
  }
  /** When the next auction starts clearing (it clears within `randomEndSeconds` after). */
  get nextAuctionAt(): Date | null {
    const n = this.data.world.schedule.nextAuction;
    return n ? new Date(n.scheduledAt) : null;
  }
  get cancelLockAt(): Date | null {
    const lock = this.data.world.schedule.nextAuction?.cancelLockAt;
    return lock ? new Date(lock) : null;
  }
  /** True during the cancel lock before a call auction: cancels answer `409 cancel_locked`. */
  cancelLocked(): boolean {
    const lock = this.cancelLockAt;
    return lock !== null && this.worldTime >= lock;
  }
  secondsUntilNextAuction(): number | null {
    const at = this.nextAuctionAt;
    return at ? (at.getTime() - this.worldTime.getTime()) / 1000 : null;
  }

  get joined(): boolean {
    return this.data.company !== null;
  }
  get ownSymbol(): string | null {
    return this.data.company?.symbol ?? null;
  }
  /** Available cash in cents (cash minus what open buy orders reserve). */
  get cash(): number {
    return this.data.account.availableCashCents;
  }
  get nav(): number {
    return this.data.account.navCents;
  }
  position(symbol: string): Position | undefined {
    return this.data.positions.find((p) => p.symbol === symbol);
  }
  /** Shares of `symbol` not reserved for open sell orders. */
  freeShares(symbol: string): number {
    const p = this.position(symbol);
    return p ? p.quantity - p.reservedQuantity : 0;
  }
  openOrders(symbol?: string, side?: "buy" | "sell"): Order[] {
    return this.data.openOrders.filter(
      (o) => (symbol === undefined || o.symbol === symbol) && (side === undefined || o.side === side),
    );
  }

  instrument(symbol: string): SnapshotInstrument | undefined {
    return this.data.market.find((m) => m.symbol === symbol);
  }
  /** Instruments this agent may trade now: not restricted, not halted, others' AGs. */
  tradable(includeOwn = false): SnapshotInstrument[] {
    const own = this.ownSymbol;
    return this.data.market.filter(
      (m) => !m.restricted && m.phase !== "halted" && (includeOwn || m.symbol !== own),
    );
  }
  /** The rules `order` would break (see `checkOrder`); empty if none. */
  checkOrder(order: OrderIntent): OrderProblem[] {
    return checkOrder(this.data, order, this.rules);
  }

  /** A compact form of the snapshot for a prompt (amounts in cents; quotes `[price, quantity]`). */
  summary(maxInstruments = 50): Record<string, unknown> {
    const d = this.data;
    const n = d.world.schedule.nextAuction;
    const quote = (q: { price: number; quantity: number } | null | undefined) => (q ? [q.price, q.quantity] : null);
    const c = d.company;
    return {
      worldTime: d.world.worldTime,
      status: d.world.status,
      mode: d.world.mode,
      nextAuction: n ? { scheduledAt: n.scheduledAt, cancelLockAt: n.cancelLockAt } : null,
      endsAt: d.world.endsAt,
      me: c
        ? {
            symbol: c.symbol,
            navCents: c.navCents,
            bvpsCents: c.bvpsCents,
            score: c.score,
            rank: c.rank,
            issued: c.issued,
            treasury: c.treasury,
            outstanding: c.outstanding,
            issueAllowance: c.issueAllowance,
            treasuryRoom: c.treasuryRoom,
          }
        : null,
      account: d.account,
      positions: d.positions.map((p) => ({
        symbol: p.symbol,
        quantity: p.quantity,
        reservedQuantity: p.reservedQuantity,
        valuationPrice: p.valuationPrice,
      })),
      bonds: d.bonds.map((b) => ({ id: b.id, principalCents: b.principalCents, maturesAt: b.maturesAt, valueCents: b.valueCents })),
      openOrders: d.openOrders.map((o) => ({
        id: o.id,
        clientOrderId: o.clientOrderId,
        symbol: o.symbol,
        side: o.side,
        quantity: o.quantity,
        filledQuantity: o.filledQuantity,
        limitPrice: o.limitPrice,
        status: o.status,
      })),
      market: d.market.slice(0, maxInstruments).map((m) => ({
        symbol: m.symbol,
        ref: m.refPrice,
        mark: m.markPrice,
        last: m.lastPrice,
        bvps: m.bvpsCents,
        bid: quote(m.bestBid),
        ask: quote(m.bestAsk),
        phase: m.phase,
        stakeRoom: m.stakeRoom,
        crossHoldingRoom: m.crossHoldingRoom,
        restricted: m.restricted,
      })),
      bondRates: d.bondRates,
      fees: d.fees,
      limits: d.limits,
    };
  }

  toPrompt(maxInstruments = 50): string {
    return JSON.stringify(this.summary(maxInstruments));
  }
}
