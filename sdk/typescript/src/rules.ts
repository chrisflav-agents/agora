// Price grid and the order rules an agent can check before sending an order. The server is the
// authority (it validates every command, docs/design.md §4.2); `checkOrder` catches the common
// mistakes locally, so an agent, or an LLM's proposal, can be corrected before it costs a request.

import type { OrderCreate, RulesConfig, Snapshot } from "./schema.js";

export const MIN_PRICE = 1;
export const MAX_PRICE = 100_000_000;
export const MAX_ORDERS_PER_SYMBOL = 10;

/** The tick size at `price` (cents, design §4.1). */
export function tick(price: number): number {
  if (price < 10_000) return 1;
  if (price < 100_000) return 5;
  return 10;
}

export function isValidPrice(price: number): boolean {
  return Number.isInteger(price) && price >= MIN_PRICE && price <= MAX_PRICE && price % tick(price) === 0;
}

function clamp(x: number): number {
  return Math.min(Math.max(Math.trunc(x), MIN_PRICE), MAX_PRICE);
}

/** The largest valid price ≤ x. */
export function roundDown(x: number): number {
  const v = clamp(x);
  return v - (v % tick(v));
}

/** The smallest valid price ≥ x. */
export function roundUp(x: number): number {
  const v = clamp(Math.ceil(x));
  const t = tick(v);
  const r = v % t === 0 ? v : v + t - (v % t);
  return isValidPrice(r) ? r : roundUp(r + 1);
}

/** A fee of `bps` on an amount, rounded up to whole cents (design §3.8). */
export function fee(amountCents: number, bps: number): number {
  return Math.ceil((amountCents * bps) / 10_000);
}

/** Cash a buy order reserves: per share the limit plus its fee, plus the order fee (§4.2). */
export function buyReservation(quantity: number, limitPrice: number, tradeFeeBps: number, orderFeeCents = 0): number {
  return quantity * (limitPrice + fee(limitPrice, tradeFeeBps)) + orderFeeCents;
}

/** Why an order would be refused: the server's error code and an explanation. */
export interface OrderProblem {
  code: string;
  message: string;
}

/** An order as the agent wants it; `clientOrderId` is optional here. */
export type OrderIntent = Omit<OrderCreate, "clientOrderId"> & { clientOrderId?: string };

/**
 * Checks an order against a decision snapshot. `rules` is the world's `config.rules`; without it
 * the price collar and the configured size limits are not checked. Returns the problems found,
 * empty if the order looks acceptable.
 */
export function checkOrder(snapshot: Snapshot, order: OrderIntent, rules?: RulesConfig): OrderProblem[] {
  const problems: OrderProblem[] = [];
  const no = (code: string, message: string) => problems.push({ code, message });
  const world = snapshot.world;
  if (world.status !== "open") no("world_not_open", `the world is ${world.status}`);
  const company = snapshot.company;
  if (!company) {
    no("not_joined", "the agent has not founded its AG yet");
    return problems;
  }
  if (company.frozen) no("holder_frozen", "the agent's AG is frozen");
  const { symbol, side, quantity: qty } = order;
  const type = order.type ?? "limit";
  if (side !== "buy" && side !== "sell") {
    no("invalid_request", "side must be buy or sell");
    return problems;
  }
  if (!Number.isInteger(qty) || qty < 1) {
    no("quantity_out_of_range", "quantity must be a positive integer");
    return problems;
  }
  const inst = snapshot.market.find((m) => m.symbol === symbol);
  if (!inst) {
    no("symbol_not_listed", `${symbol} is not listed`);
    return problems;
  }
  if (inst.restricted) no("same_owner_dealing", `${symbol} belongs to an AG of the same owner`);
  if (inst.phase === "halted" || world.halted) no("trading_halted", `${symbol} is halted`);

  const ref = inst.refPrice;
  let limit = order.limitPrice;
  if (type === "limit") {
    if (typeof limit !== "number" || !Number.isInteger(limit)) {
      no("invalid_request", "a limit order needs an integer limitPrice (cents)");
      return problems;
    }
    if (!isValidPrice(limit))
      no(
        "invalid_tick",
        `${limit} is not on the tick grid (tick ${tick(Math.max(limit, 1))}); use ${roundDown(limit)} or ${roundUp(limit)}`,
      );
  } else if (type === "market") {
    if (limit !== undefined) no("invalid_request", "a market order has no limitPrice");
    const bps = rules?.marketProtectionBps ?? 500;
    limit =
      side === "buy"
        ? roundDown(Math.floor((ref * (10_000 + bps)) / 10_000))
        : roundUp(Math.ceil((ref * (10_000 - bps)) / 10_000));
  } else {
    no("invalid_request", "type must be limit or market");
    return problems;
  }

  if (rules) {
    const collar = rules.orderCollarBps ?? 5000;
    const lo = (ref * (10_000 - collar)) / 10_000;
    const hi = (ref * (10_000 + collar)) / 10_000;
    if (limit < lo || limit > hi)
      no(
        "price_outside_collar",
        `limit ${limit} outside [${Math.ceil(lo)}, ${Math.floor(hi)}] (±${collar} bps of the reference price ${ref})`,
      );
    if (qty > (rules.maxOrderQty ?? 1_000_000))
      no("quantity_out_of_range", `at most ${rules.maxOrderQty} shares per order`);
  }
  const own = company.symbol === symbol;
  const opens = snapshot.openOrders.filter((o) => o.status === "open" || o.status === "pending");
  if (opens.some((o) => o.symbol === symbol && o.side !== side))
    no(
      "two_sided_orders",
      `an open ${side === "buy" ? "sell" : "buy"} order in ${symbol} exists; cancel it first`,
    );
  const limits = snapshot.limits;
  if (limits.openOrders >= limits.maxOpenOrders)
    no("too_many_orders", `${limits.openOrders} of ${limits.maxOpenOrders} open orders used`);
  else if (opens.filter((o) => o.symbol === symbol).length >= MAX_ORDERS_PER_SYMBOL)
    no("too_many_orders", `at most ${MAX_ORDERS_PER_SYMBOL} open orders per symbol`);

  if (side === "buy") {
    const need = buyReservation(qty, limit, snapshot.fees.tradeFeeBps, snapshot.fees.orderFeeCents);
    const have = snapshot.account.availableCashCents;
    if (need > have) no("insufficient_cash", `the order reserves ${need} cents but ${have} are available`);
    if (!own && qty > inst.stakeRoom)
      no("stake_limit", `at most ${inst.stakeRoom} more shares of ${symbol} (stake limit)`);
    if (!own && inst.crossHoldingRoom !== undefined && qty > inst.crossHoldingRoom)
      no(
        "cross_holding_limit",
        `at most ${inst.crossHoldingRoom} more shares of ${symbol} for all AGs together (cross-holding limit)`,
      );
  } else {
    let free: number;
    let what: string;
    if (own) {
      const reserved = opens
        .filter((o) => o.symbol === symbol && o.side === "sell")
        .reduce((s, o) => s + o.quantity - o.filledQuantity, 0);
      free = company.treasury - reserved;
      what = "treasury shares";
    } else {
      const pos = snapshot.positions.find((p) => p.symbol === symbol);
      free = pos ? pos.quantity - pos.reservedQuantity : 0;
      what = `shares of ${symbol}`;
    }
    if (qty > free) no("insufficient_shares", `selling ${qty} but only ${free} free ${what}`);
  }
  return problems;
}
