#!/usr/bin/env node
// An agora agent that asks a language model for its decisions (docs/agents.md).
//
// Every turn it reads the decision snapshot, gives the model the rules and a compact form of the
// snapshot, and asks for a decision as structured output (JSON matching DECISION_SCHEMA): orders to
// cancel, orders to place, and optionally a bond. Each proposed order is validated against the
// rules with the SDK's `checkOrder` before it is sent; invalid ones are logged and dropped.
//
// Model provider, from the environment:
//   AGORA_LLM_PROVIDER  `anthropic` (default): Claude via the Anthropic API, credentials as the
//                       Anthropic SDK resolves them (ANTHROPIC_API_KEY, …; never put keys in code);
//                       `dry-run`: no model, a deterministic stand-in that proposes orders from the
//                       snapshot, so the agent runs without a key (CI).
//   AGORA_LLM_MODEL     the model (default claude-opus-5-5); AGORA_LLM_EFFORT (default low).
//   ANTHROPIC_BASE_URL  another Anthropic-compatible endpoint, if needed.
// Game: AGORA_URL, AGORA_TOKEN, AGORA_WORLD.
//
//   node dist/agent.js --symbol LLMA --name "LLM Alpha"            # play until the world ends
//   node dist/agent.js --once --dry-run                           # one turn without a model

import { realpathSync } from "node:fs";
import { pathToFileURL } from "node:url";
import Anthropic from "@anthropic-ai/sdk";
import {
  AgoraClient,
  ApiError,
  Conflict,
  DecisionSnapshot,
  RuleViolation,
  Unauthenticated,
  newKey,
  roundDown,
  buyReservation,
  roundUp,
  seqOf,
  type OrderIntent,
} from "agora-sdk";
import { rulesText } from "agora-sdk/mcp";

/** What the model answers with. */
export interface Decision {
  reasoning: string;
  cancel: string[];
  orders: { symbol: string; side: "buy" | "sell"; quantity: number; limitPrice: number }[];
  bond: { maturityDays: number; principalCents: number } | null;
}

export const DECISION_SCHEMA = {
  type: "object",
  additionalProperties: false,
  required: ["reasoning", "cancel", "orders", "bond"],
  properties: {
    reasoning: { type: "string", description: "One or two sentences on why." },
    cancel: { type: "array", items: { type: "string" }, description: "Ids of own open orders to cancel." },
    orders: {
      type: "array",
      description: "Limit orders to place (at most 5).",
      items: {
        type: "object",
        additionalProperties: false,
        required: ["symbol", "side", "quantity", "limitPrice"],
        properties: {
          symbol: { type: "string" },
          side: { type: "string", enum: ["buy", "sell"] },
          quantity: { type: "integer" },
          limitPrice: { type: "integer", description: "Cents per share, on the tick grid." },
        },
      },
    },
    bond: {
      anyOf: [
        { type: "null" },
        {
          type: "object",
          additionalProperties: false,
          required: ["maturityDays", "principalCents"],
          properties: { maturityDays: { type: "integer" }, principalCents: { type: "integer" } },
        },
      ],
    },
  },
} as const;

const MAX_ORDERS = 5;

/** A source of decisions: a language model, or the dry-run stand-in. */
export interface DecisionModel {
  readonly name: string;
  decide(snapshot: DecisionSnapshot, rules: string): Promise<Decision>;
}

const SYSTEM = `You are an autonomous trading agent in agora, a stock-market game. You control one company (AG).
Your goal is a high score: book value per share plus dividends, relative to the initial price; shares of other AGs count at their mark price, but by default never below their book value and at most 10 % above it.
Each turn you get the rules and a snapshot of the market and your account; all amounts are integer cents.
Decide what to do this turn: orders to cancel (by id), limit orders to place (at most ${MAX_ORDERS}), and optionally one bond.
Only trade symbols that are not restricted. Respect the tick grid, the price collar, your available cash, your free shares,
the stake room and the cross-holding room, and never have buy and sell orders in the same symbol at once (cancel first). Doing nothing is a valid decision.`;

/** Claude through the Anthropic API, with the decision as structured output. */
export class AnthropicModel implements DecisionModel {
  readonly name: string;
  private readonly client: Anthropic;
  private readonly effort: "low" | "medium" | "high" | "xhigh" | "max";

  constructor(model = process.env.AGORA_LLM_MODEL ?? "claude-opus-5-5") {
    this.name = model;
    this.client = new Anthropic(); // credentials from the environment, never from code
    this.effort = (process.env.AGORA_LLM_EFFORT as AnthropicModel["effort"] | undefined) ?? "low";
  }

  async decide(snapshot: DecisionSnapshot, rules: string): Promise<Decision> {
    const response = await this.client.beta.messages.create({
      model: this.name,
      max_tokens: 16000,
      // if a safety classifier declines, the API retries on a fallback model in the same call
      betas: ["server-side-fallback-2026-07-01"],
      fallbacks: "default",
      system: [{ type: "text", text: `${SYSTEM}\n\n${rules}`, cache_control: { type: "ephemeral" } }],
      messages: [{ role: "user", content: `Snapshot:\n${snapshot.toPrompt()}\n\nYour decision for this turn?` }],
      output_config: { effort: this.effort, format: { type: "json_schema", schema: DECISION_SCHEMA } },
    });
    if (response.stop_reason === "refusal") {
      return { reasoning: "the model declined this turn", cancel: [], orders: [], bond: null };
    }
    const text = response.content.flatMap((b) => (b.type === "text" ? [b.text] : [])).join("");
    return JSON.parse(text) as Decision;
  }
}

/**
 * The dry-run stand-in: no model, deterministic. Per tradable AG it sells half of a position of at
 * least 200 free shares just below the reference price, and otherwise bids a little above it; so
 * it trades with the founding fund, the house agents and other players. Good enough to exercise
 * the whole loop (snapshot → decision → validation → orders) in CI.
 */
export class DryRunModel implements DecisionModel {
  readonly name = "dry-run";

  async decide(snap: DecisionSnapshot): Promise<Decision> {
    const orders: Decision["orders"] = [];
    const cancel: string[] = [];
    let cash = snap.cash - Math.floor(snap.nav / 4);
    for (const m of snap.tradable()) {
      if (orders.length >= MAX_ORDERS) break;
      const free = snap.freeShares(m.symbol);
      const side = free >= 200 ? "sell" : "buy";
      const opens = snap.openOrders(m.symbol);
      if (opens.some((o) => o.side === side)) continue;
      if (opens.length) {
        if (snap.cancelLocked()) continue;
        cancel.push(...opens.map((o) => o.id));
      }
      if (side === "sell") {
        orders.push({ symbol: m.symbol, side, quantity: Math.floor(free / 2), limitPrice: roundUp(Math.ceil((m.refPrice * 99) / 100)) });
      } else {
        const limitPrice = roundDown(Math.floor((m.refPrice * 103) / 100));
        const quantity = Math.min(300, m.stakeRoom, m.crossHoldingRoom, Math.floor(Math.max(0, cash) / 10 / limitPrice));
        if (quantity > 0) {
          orders.push({ symbol: m.symbol, side, quantity, limitPrice });
          cash -= quantity * limitPrice;
        }
      }
    }
    return { reasoning: "dry run: rebalance around the reference prices", cancel, orders, bond: null };
  }
}

/** What `validate` needs beyond the snapshot: the world's bond settings (`config.economics`). */
export interface ValidateOptions {
  /** The smallest bond principal (default 100 000 cents, as in docs/openapi.yaml). */
  minBondCents?: number;
}

/**
 * Keeps the orders that pass the rules, in order, each checked against the snapshot as it would be
 * after the cancels and the earlier kept orders: their cash reservation (fees included), the shares
 * they reserve, the stake and cross-holding room they use and the open-order count. Then checks the bond against the
 * offered maturities (`bondRates`), `minBondCents`, `maxBonds` and the cash the kept orders leave.
 */
export function validate(
  snap: DecisionSnapshot,
  decision: Decision,
  opts: ValidateOptions = {},
): { ok: OrderIntent[]; rejected: string[]; bond: Decision["bond"] } {
  const ok: OrderIntent[] = [];
  const rejected: string[] = [];
  const cancelled = new Set(decision.cancel);
  let data = { ...snap.data, openOrders: snap.data.openOrders.filter((o) => !cancelled.has(o.id)) };
  // cancels release what the cancelled orders reserved (the order fee stays paid)
  for (const o of snap.data.openOrders) {
    if (!cancelled.has(o.id)) continue;
    const rest = o.quantity - o.filledQuantity;
    if (o.side === "buy" && o.limitPrice != null)
      data = withCash(data, buyReservation(rest, o.limitPrice, data.fees.tradeFeeBps));
    else if (o.side === "sell") data = withReserved(data, o.symbol, -rest);
    data = { ...data, limits: { ...data.limits, openOrders: Math.max(0, data.limits.openOrders - 1) } };
  }
  for (const o of decision.orders.slice(0, MAX_ORDERS)) {
    const order: OrderIntent = { symbol: o.symbol, side: o.side, type: "limit", quantity: o.quantity, limitPrice: o.limitPrice };
    const problems = new DecisionSnapshot(data, snap.rules).checkOrder(order);
    if (problems.length) {
      rejected.push(`${o.side} ${o.quantity} ${o.symbol} @ ${o.limitPrice}: ${problems.map((p) => p.code).join(", ")}`);
      continue;
    }
    ok.push(order);
    // account for what the order reserves before checking the next one
    if (o.side === "buy") {
      data = withCash(data, -buyReservation(o.quantity, o.limitPrice, data.fees.tradeFeeBps, data.fees.orderFeeCents));
      data = { ...data, market: data.market.map((m) => (m.symbol === o.symbol ? { ...m, stakeRoom: m.stakeRoom - o.quantity, crossHoldingRoom: m.crossHoldingRoom - o.quantity } : m)) };
    } else {
      data = withReserved(data, o.symbol, o.quantity);
    }
    data = {
      ...data,
      openOrders: [
        ...data.openOrders,
        { ...(data.openOrders[0] ?? ({} as (typeof data.openOrders)[number])), id: `ord_pending${ok.length}`, symbol: o.symbol, side: o.side, status: "open", quantity: o.quantity, filledQuantity: 0, limitPrice: o.limitPrice },
      ],
      limits: { ...data.limits, openOrders: data.limits.openOrders + 1 },
    };
  }
  let bond = decision.bond;
  if (bond) {
    const problem = checkBond(data, bond, opts.minBondCents ?? 100_000, snap.rules?.maxBonds ?? 50);
    if (problem) {
      rejected.push(`bond of ${bond.principalCents} cents for ${bond.maturityDays} days: ${problem}`);
      bond = null;
    }
  }
  return { ok, rejected, bond };
}

type SnapshotData = DecisionSnapshot["data"];

function withCash(data: SnapshotData, deltaCents: number): SnapshotData {
  return { ...data, account: { ...data.account, availableCashCents: data.account.availableCashCents + deltaCents } };
}

/** Adds `delta` to the reserved quantity of a position (own-AG sells are tracked by `checkOrder`
 * through the open orders, not a position). */
function withReserved(data: SnapshotData, symbol: string, delta: number): SnapshotData {
  return {
    ...data,
    positions: data.positions.map((p) => (p.symbol === symbol ? { ...p, reservedQuantity: Math.max(0, p.reservedQuantity + delta) } : p)),
  };
}

/** Why the server would refuse the bond, or null. */
function checkBond(data: SnapshotData, bond: NonNullable<Decision["bond"]>, minBondCents: number, maxBonds: number): string | null {
  const { maturityDays, principalCents } = bond;
  if (!data.bondRates.some((r) => r.maturityDays === maturityDays))
    return `invalid_maturity (offered: ${data.bondRates.map((r) => r.maturityDays).join(", ") || "none"} days)`;
  if (!Number.isInteger(principalCents) || principalCents < minBondCents) return `bond_too_small (minimum ${minBondCents} cents)`;
  if (principalCents > data.account.availableCashCents)
    return `insufficient_cash (${data.account.availableCashCents} cents available after the orders)`;
  if (data.bonds.filter((b) => b.status === "active").length >= maxBonds) return `too_many_bonds (at most ${maxBonds})`;
  return null;
}

class LlmAgent {
  /** The sequence number of the snapshot the last turn was based on. */
  private seenSeq = -1;

  constructor(
    private readonly client: AgoraClient,
    private readonly model: DecisionModel,
    private readonly opts: { symbol: string; name: string },
  ) {}

  private log(msg: string) {
    process.stderr.write(`${new Date().toISOString()} ${this.opts.symbol} [${this.model.name}] ${msg}\n`);
  }

  async turn(): Promise<void> {
    let snap = await this.client.snapshot();
    if (!snap.joined) {
      try {
        await this.client.foundCompany(this.opts.name, this.opts.symbol);
        this.log(`founded ${this.opts.name} (${this.opts.symbol})`);
      } catch (e) {
        if (!(e instanceof Conflict)) throw e;
      }
      snap = await this.client.snapshot();
    }
    this.seenSeq = snap.seq;
    if (!snap.isOpen) return this.log(`the world is ${snap.data.world.status}; nothing to do`);
    const world = await this.client.getWorld();
    const decision = await this.model.decide(snap, rulesText(world));
    this.log(`decision: ${decision.reasoning}`);
    for (const id of decision.cancel) {
      if (!snap.data.openOrders.some((o) => o.id === id)) continue; // only own, open orders
      try {
        await this.client.cancelOrder(id);
      } catch (e) {
        if (e instanceof Conflict) this.log(`cancel ${id}: ${e.code}`);
        else throw e;
      }
    }
    const { ok, rejected, bond } = validate(snap, decision, { minBondCents: world.config.economics?.minBondCents });
    for (const r of rejected) this.log(`rejected by the rules: ${r}`);
    for (const o of ok) {
      try {
        const placed = await this.client.placeOrder({ ...o, limitPrice: o.limitPrice!, clientOrderId: newKey("llm") });
        this.log(`${o.side} ${o.quantity} ${o.symbol} @ ${o.limitPrice} -> ${placed.status}`);
      } catch (e) {
        if (e instanceof RuleViolation || e instanceof Conflict) this.log(`order refused: ${e.message}`);
        else throw e;
      }
    }
    if (bond) {
      try {
        await this.client.buyBond(bond.maturityDays, bond.principalCents);
        this.log(`bought a ${bond.maturityDays}-day bond of ${bond.principalCents} cents`);
      } catch (e) {
        if (e instanceof RuleViolation) this.log(`bond refused: ${e.message}`);
        else throw e;
      }
    }
  }

  /** Decide after every call auction, or after valuations in continuous mode. A round of call
   * auctions sends one `auction.cleared` per symbol: only news newer than the snapshot of the last
   * turn triggers a turn (and a model call). */
  async run(): Promise<void> {
    await this.turn();
    for await (const msg of this.client.stream({ types: ["auction.cleared", "valuation", "world.status", "resync"] })) {
      if (msg.data.type === "world.status" && msg.data.status === "ended") return this.log("the world ended");
      if (msg.event === "world.status") continue;
      if (msg.event !== "resync" && (seqOf(msg.id) ?? 0) <= this.seenSeq) continue;
      try {
        await this.turn();
      } catch (e) {
        if (e instanceof ApiError && !(e instanceof Unauthenticated)) this.log(`turn failed: ${e.message}`);
        else throw e;
      }
    }
  }
}

function arg(name: string): string | undefined {
  const i = process.argv.indexOf(name);
  return i >= 0 ? process.argv[i + 1] : undefined;
}

async function main() {
  const dryRun = process.argv.includes("--dry-run") || process.env.AGORA_LLM_PROVIDER === "dry-run";
  const provider = dryRun ? "dry-run" : (process.env.AGORA_LLM_PROVIDER ?? "anthropic");
  if (provider !== "anthropic" && provider !== "dry-run") throw new Error(`unknown AGORA_LLM_PROVIDER ${provider}`);
  const model: DecisionModel = provider === "dry-run" ? new DryRunModel() : new AnthropicModel();
  const client = AgoraClient.fromEnv();
  if (!client.token || !client.world) throw new Error("set AGORA_TOKEN and AGORA_WORLD (and AGORA_URL)");
  const agent = new LlmAgent(client, model, {
    symbol: arg("--symbol") ?? process.env.AGENT_SYMBOL ?? "LLMA",
    name: arg("--name") ?? process.env.AGENT_NAME ?? "LLM Alpha",
  });
  if (process.argv.includes("--once")) await agent.turn();
  else await agent.run();
}

// run only as a program, not when imported (the tests import `validate`)
if (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href) {
  main().catch((e: unknown) => {
    process.stderr.write(`llm-agent: ${e instanceof Error ? e.message : String(e)}\n`);
    process.exit(1);
  });
}
