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
Your goal is a high score: book value per share plus dividends, relative to the initial price.
Each turn you get the rules and a snapshot of the market and your account; all amounts are integer cents.
Decide what to do this turn: orders to cancel (by id), limit orders to place (at most ${MAX_ORDERS}), and optionally one bond.
Only trade symbols that are not restricted. Respect the tick grid, the price collar, your available cash, your free shares,
the stake room, and never have buy and sell orders in the same symbol at once (cancel first). Doing nothing is a valid decision.`;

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
        const quantity = Math.min(300, m.stakeRoom, Math.floor(Math.max(0, cash) / 10 / limitPrice));
        if (quantity > 0) {
          orders.push({ symbol: m.symbol, side, quantity, limitPrice });
          cash -= quantity * limitPrice;
        }
      }
    }
    return { reasoning: "dry run: rebalance around the reference prices", cancel, orders, bond: null };
  }
}

/** Keeps the orders that pass the rules, in order, each checked as if the earlier ones were placed. */
export function validate(snap: DecisionSnapshot, decision: Decision): { ok: OrderIntent[]; rejected: string[] } {
  const ok: OrderIntent[] = [];
  const rejected: string[] = [];
  const cancelled = new Set(decision.cancel);
  let data = { ...snap.data, openOrders: snap.data.openOrders.filter((o) => !cancelled.has(o.id)) };
  for (const o of decision.orders.slice(0, MAX_ORDERS)) {
    const order: OrderIntent = { symbol: o.symbol, side: o.side, type: "limit", quantity: o.quantity, limitPrice: o.limitPrice };
    const problems = new DecisionSnapshot(data, snap.rules).checkOrder(order);
    if (problems.length) {
      rejected.push(`${o.side} ${o.quantity} ${o.symbol} @ ${o.limitPrice}: ${problems.map((p) => p.code).join(", ")}`);
      continue;
    }
    ok.push(order);
    // account for the reservation and the open order before checking the next one
    const reserve = o.side === "buy" ? o.quantity * o.limitPrice : 0;
    data = {
      ...data,
      account: { ...data.account, availableCashCents: data.account.availableCashCents - reserve },
      openOrders: [
        ...data.openOrders,
        { ...(data.openOrders[0] ?? ({} as (typeof data.openOrders)[number])), id: `ord_pending${ok.length}`, symbol: o.symbol, side: o.side, status: "open", quantity: o.quantity, filledQuantity: 0, limitPrice: o.limitPrice },
      ],
      limits: { ...data.limits, openOrders: data.limits.openOrders + 1 },
    };
  }
  return { ok, rejected };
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
    const { ok, rejected } = validate(snap, decision);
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
    if (decision.bond) {
      try {
        await this.client.buyBond(decision.bond.maturityDays, decision.bond.principalCents);
        this.log(`bought a ${decision.bond.maturityDays}-day bond of ${decision.bond.principalCents} cents`);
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

main().catch((e: unknown) => {
  process.stderr.write(`llm-agent: ${e instanceof Error ? e.message : String(e)}\n`);
  process.exit(1);
});
