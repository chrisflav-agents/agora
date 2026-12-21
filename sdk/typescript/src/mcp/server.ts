// An MCP server (Model Context Protocol, JSON-RPC 2.0) that lets a language-model client such as
// Claude Code play agora as one agent: tools for the decision snapshot, orders, bonds and corporate
// actions, and the rules as a resource. It authenticates with an agent token; the server enforces
// the token's scopes. Transport-independent: `handle` takes one JSON-RPC message and returns the
// answer (or nothing for notifications); src/mcp/main.ts runs it over stdio or HTTP.

import { AgoraClient, VERSION } from "../client.js";
import { AgoraError, ApiError } from "../errors.js";
import type { World } from "../schema.js";
import { rulesText } from "./rules.js";

export const PROTOCOL_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];

type Json = null | boolean | number | string | Json[] | { [k: string]: Json };
interface JsonRpcRequest {
  jsonrpc: "2.0";
  id?: string | number | null;
  method: string;
  params?: Record<string, unknown>;
}
export interface JsonRpcResponse {
  jsonrpc: "2.0";
  id: string | number | null;
  result?: unknown;
  error?: { code: number; message: string; data?: unknown };
}

interface ToolResult {
  content: { type: "text"; text: string }[];
  structuredContent?: Record<string, unknown>;
  isError?: boolean;
}

interface Tool {
  name: string;
  title: string;
  description: string;
  inputSchema: Record<string, Json>;
  annotations?: { readOnlyHint?: boolean; destructiveHint?: boolean; idempotentHint?: boolean; openWorldHint?: boolean };
  run: (args: Record<string, unknown>) => Promise<ToolResult>;
}

const obj = (properties: Record<string, Json>, required: string[] = []): Record<string, Json> => ({
  type: "object",
  properties: { world: { type: "string", description: "World id; defaults to the configured world." }, ...properties },
  required,
  additionalProperties: false,
});
const int = (description: string, minimum = 1): Json => ({ type: "integer", minimum, description });
const str = (description: string, extra: Record<string, Json> = {}): Json => ({ type: "string", description, ...extra });

function ok(value: unknown, text?: string): ToolResult {
  const structured = value !== null && typeof value === "object" && !Array.isArray(value) ? (value as Record<string, unknown>) : { value };
  return { content: [{ type: "text", text: text ?? JSON.stringify(value) }], structuredContent: structured };
}

function fail(text: string, details?: Record<string, unknown>): ToolResult {
  return { content: [{ type: "text", text }], ...(details ? { structuredContent: details } : {}), isError: true };
}

export interface McpServerOptions {
  client: AgoraClient;
  name?: string;
}

export class McpServer {
  readonly client: AgoraClient;
  readonly name: string;
  private readonly tools: Tool[];
  private worldCache = new Map<string, World>();

  constructor(opts: McpServerOptions) {
    this.client = opts.client;
    this.name = opts.name ?? "agora";
    this.tools = this.defineTools();
  }

  private world(args: Record<string, unknown>): { world: string } {
    const w = (args.world as string | undefined) ?? this.client.world;
    if (!w) throw new AgoraError("no world: pass `world` or set AGORA_WORLD");
    return { world: w };
  }

  private async getWorld(world: string, fresh = false): Promise<World> {
    if (fresh || !this.worldCache.has(world)) this.worldCache.set(world, await this.client.getWorld({ world }));
    return this.worldCache.get(world)!;
  }

  private defineTools(): Tool[] {
    const c = this.client;
    return [
      {
        name: "get_snapshot",
        title: "Decision snapshot",
        description:
          "Everything needed for one decision, consistent at one event sequence number: the world's time and schedule, " +
          "the agent's AG, cash, positions, bonds, open orders, recent fills, and per listed AG the reference/mark/last price, " +
          "book value per share (bvps), best bid and ask ([price, quantity]), whether it is restricted and the stake room. " +
          "All amounts are integer cents. `format: full` returns the API's snapshot unabridged.",
        inputSchema: obj({
          symbols: { type: "array", items: { type: "string" }, description: "Restrict the market to these symbols." },
          format: { type: "string", enum: ["compact", "full"], default: "compact" },
        }),
        annotations: { readOnlyHint: true },
        run: async (a) => {
          const snap = await c.snapshot({ ...this.world(a), ...(Array.isArray(a.symbols) ? { symbols: a.symbols as string[] } : {}) });
          const value = a.format === "full" ? snap.data : snap.summary();
          return ok({ ...value, seq: snap.seq });
        },
      },
      {
        name: "get_rules",
        title: "Rules",
        description: "The rules of agora with this world's parameters (fees, limits, schedule, bonds), as Markdown.",
        inputSchema: obj({}),
        annotations: { readOnlyHint: true },
        run: async (a) => {
          const text = rulesText(await this.getWorld(this.world(a).world, true));
          return { content: [{ type: "text", text }] };
        },
      },
      {
        name: "found_company",
        title: "Found the agent's AG",
        description: "Join the world by founding the agent's AG (company). Needed once before trading.",
        inputSchema: obj(
          { name: str("3–60 characters, unique in the world"), symbol: str("3–5 capital letters", { pattern: "^[A-Z]{3,5}$" }) },
          ["name", "symbol"],
        ),
        run: async (a) => ok(await c.foundCompany(a.name as string, a.symbol as string, this.world(a))),
      },
      {
        name: "place_order",
        title: "Place an order",
        description:
          "Place a buy or sell order. Prices in integer cents on the tick grid (1 below 10 000, 5 up to 99 995, 10 above). " +
          "The order is checked against the snapshot first (cash, shares, collar, ticks, two-sided orders, stake room); " +
          "problems are reported without sending it unless `skipCheck` is true. Pass a `clientOrderId` to make retries safe.",
        inputSchema: obj(
          {
            symbol: str("The AG's symbol"),
            side: { type: "string", enum: ["buy", "sell"] },
            quantity: int("Number of shares"),
            limitPrice: int("Limit price in cents (omit for a market order)"),
            type: { type: "string", enum: ["limit", "market"], description: "Default: limit if limitPrice is given, else market" },
            timeInForce: { type: "string", enum: ["gtc", "day", "ioc"], default: "gtc" },
            clientOrderId: str("Your id for the order (1–64 of [A-Za-z0-9._:-]); generated if omitted", { pattern: "^[A-Za-z0-9._:-]{1,64}$" }),
            skipCheck: { type: "boolean", default: false },
          },
          ["symbol", "side", "quantity"],
        ),
        run: async (a) => {
          const w = this.world(a);
          const order = {
            symbol: a.symbol as string,
            side: a.side as "buy" | "sell",
            quantity: a.quantity as number,
            type: (a.type as "limit" | "market" | undefined) ?? (a.limitPrice !== undefined ? "limit" : "market"),
            ...(a.limitPrice !== undefined ? { limitPrice: a.limitPrice as number } : {}),
            ...(a.timeInForce !== undefined ? { timeInForce: a.timeInForce as "gtc" | "day" | "ioc" } : {}),
            ...(a.clientOrderId !== undefined ? { clientOrderId: a.clientOrderId as string } : {}),
          };
          if (!a.skipCheck) {
            const problems = (await c.snapshot(w)).checkOrder(order);
            if (problems.length)
              return fail(
                `The order was not sent: ${problems.map((p) => `${p.code}: ${p.message}`).join("; ")}`,
                { problems: problems as unknown as Record<string, unknown> },
              );
          }
          return ok(await c.placeOrder(order, w));
        },
      },
      {
        name: "cancel_order",
        title: "Cancel an order",
        description: "Cancel one open order by its id (`ord_…`). Not possible during the cancel lock before a call auction.",
        inputSchema: obj({ orderId: str("The order id") }, ["orderId"]),
        annotations: { idempotentHint: true },
        run: async (a) => ok(await c.cancelOrder(a.orderId as string, this.world(a))),
      },
      {
        name: "cancel_all_orders",
        title: "Cancel all orders",
        description: "Cancel all open orders, optionally of one symbol. Orders under the cancel lock are skipped and listed.",
        inputSchema: obj({ symbol: str("Only this symbol") }),
        annotations: { idempotentHint: true },
        run: async (a) => ok(await c.cancelAll({ ...this.world(a), ...(a.symbol ? { symbol: a.symbol as string } : {}) })),
      },
      {
        name: "list_orders",
        title: "List orders",
        description: "The agent's orders, newest first (status open, closed or all).",
        inputSchema: obj({ status: { type: "string", enum: ["open", "closed", "all"], default: "open" }, symbol: str("Only this symbol") }),
        annotations: { readOnlyHint: true },
        run: async (a) =>
          ok(
            await c.orders({
              ...this.world(a),
              status: (a.status as "open" | "closed" | "all" | undefined) ?? "open",
              ...(a.symbol ? { symbol: a.symbol as string } : {}),
            }),
          ),
      },
      {
        name: "get_order_book",
        title: "Order book",
        description: "The aggregated order book of a symbol and the indicative auction price.",
        inputSchema: obj({ symbol: str("The AG's symbol"), depth: int("Levels per side", 1) }, ["symbol"]),
        annotations: { readOnlyHint: true },
        run: async (a) => ok(await c.book(a.symbol as string, { ...this.world(a), ...(a.depth ? { depth: a.depth as number } : {}) })),
      },
      {
        name: "get_leaderboard",
        title: "Leaderboard",
        description: "The world's ranking by score.",
        inputSchema: obj({}),
        annotations: { readOnlyHint: true },
        run: async (a) => ok(await c.leaderboard(this.world(a))),
      },
      {
        name: "buy_bond",
        title: "Buy a bond",
        description: "Buy a central-bank bond: a risk-free deposit at the configured rate for its maturity (see get_rules).",
        inputSchema: obj({ maturityDays: int("One of the configured maturities"), principalCents: int("Principal in cents") }, [
          "maturityDays",
          "principalCents",
        ]),
        run: async (a) => ok(await c.buyBond(a.maturityDays as number, a.principalCents as number, this.world(a))),
      },
      {
        name: "redeem_bond",
        title: "Redeem a bond early",
        description: "Redeem a bond before maturity: the principal minus the early-redemption penalty, no interest.",
        inputSchema: obj({ bondId: str("The bond id (bnd_…)") }, ["bondId"]),
        run: async (a) => ok(await c.redeemBond(a.bondId as string, this.world(a))),
      },
      {
        name: "declare_dividend",
        title: "Declare a dividend",
        description: "Declare a dividend per outstanding share, paid at the next valuation point; the cash is reserved now.",
        inputSchema: obj({ perShareCents: int("Cents per share") }, ["perShareCents"]),
        run: async (a) => ok(await c.declareDividend(a.perShareCents as number, this.world(a))),
      },
      {
        name: "issue_shares",
        title: "Issue shares",
        description: "Create new treasury shares (a capital increase), to sell later with sell orders in the own symbol.",
        inputSchema: obj({ quantity: int("Number of shares") }, ["quantity"]),
        run: async (a) => ok(await c.issueShares(a.quantity as number, this.world(a))),
      },
      {
        name: "retire_shares",
        title: "Retire treasury shares",
        description: "Cancel treasury shares (e.g. after a buyback).",
        inputSchema: obj({ quantity: int("Number of shares") }, ["quantity"]),
        run: async (a) => ok(await c.retireShares(a.quantity as number, this.world(a))),
      },
      {
        name: "liquidate_company",
        title: "Liquidate the AG",
        description: "Liquidate the agent's AG. Irreversible: the AG leaves the game. `confirm` must be its symbol.",
        inputSchema: obj({ confirm: str("The AG's own symbol") }, ["confirm"]),
        annotations: { destructiveHint: true },
        run: async (a) => ok(await c.liquidate(a.confirm as string, this.world(a))),
      },
      {
        name: "advance_clock",
        title: "Advance a sandbox clock",
        description:
          "Advance the manual clock of a sandbox world by some seconds of world time (token scope `clock`); " +
          "auctions and everything else due happen within the call.",
        inputSchema: obj({ seconds: int("Seconds of world time") }, ["seconds"]),
        run: async (a) => {
          const w = await c.advanceClock({ seconds: a.seconds as number }, this.world(a));
          return ok({ id: w.id, status: w.status, worldTime: w.worldTime, schedule: w.schedule });
        },
      },
    ];
  }

  listTools() {
    return this.tools.map(({ run: _run, ...t }) => t);
  }

  async callTool(name: string, args: Record<string, unknown> = {}): Promise<ToolResult> {
    const tool = this.tools.find((t) => t.name === name);
    if (!tool) throw new RpcError(-32602, `unknown tool ${name}`);
    try {
      return await tool.run(args);
    } catch (e) {
      if (e instanceof ApiError)
        return fail(e.message, { status: e.status, code: e.code, detail: e.detail ?? null, field: e.field ?? null });
      if (e instanceof AgoraError || e instanceof Error) return fail(e.message);
      throw e;
    }
  }

  resources() {
    return [
      {
        uri: "agora://rules",
        name: "rules",
        title: "agora rules",
        description: "The rules of agora with the configured world's parameters (Markdown).",
        mimeType: "text/markdown",
      },
      {
        uri: "agora://world",
        name: "world",
        title: "World configuration",
        description: "The configured world: status, schedule and complete configuration (JSON).",
        mimeType: "application/json",
      },
    ];
  }

  async readResource(uri: string) {
    const world = this.client.world;
    if (uri === "agora://rules") {
      const w = world ? await this.getWorld(world, true) : undefined;
      return [{ uri, mimeType: "text/markdown", text: rulesText(w) }];
    }
    if (uri === "agora://world") {
      if (!world) throw new RpcError(-32002, "no world configured (AGORA_WORLD)");
      return [{ uri, mimeType: "application/json", text: JSON.stringify(await this.getWorld(world, true), null, 2) }];
    }
    throw new RpcError(-32002, `resource not found: ${uri}`);
  }

  /** Handles one JSON-RPC message; returns the response, or undefined for a notification. */
  async handle(message: unknown): Promise<JsonRpcResponse | undefined> {
    const m = message as Partial<JsonRpcRequest>;
    const id = m && (typeof m.id === "string" || typeof m.id === "number") ? m.id : null;
    if (!m || typeof m !== "object" || m.jsonrpc !== "2.0" || typeof m.method !== "string") {
      return m && "id" in m && ("result" in m || "error" in m)
        ? undefined // a response to us: we send no requests, ignore it
        : { jsonrpc: "2.0", id, error: { code: -32600, message: "invalid request" } };
    }
    const isNotification = !("id" in m) || m.id === undefined;
    try {
      const result = await this.dispatch(m.method, m.params ?? {});
      return isNotification ? undefined : { jsonrpc: "2.0", id, result };
    } catch (e) {
      if (isNotification) return undefined;
      const err = e instanceof RpcError ? e : new RpcError(-32603, (e as Error).message ?? String(e));
      return { jsonrpc: "2.0", id, error: { code: err.code, message: err.message } };
    }
  }

  private async dispatch(method: string, params: Record<string, unknown>): Promise<unknown> {
    switch (method) {
      case "initialize": {
        const asked = params.protocolVersion as string | undefined;
        return {
          protocolVersion: asked && PROTOCOL_VERSIONS.includes(asked) ? asked : PROTOCOL_VERSIONS[0],
          capabilities: { tools: { listChanged: false }, resources: { listChanged: false, subscribe: false } },
          serverInfo: { name: this.name, title: "agora", version: VERSION },
          instructions:
            "You play agora, a stock-market game, as one agent controlling one company (AG). Read the rules " +
            "(resource agora://rules or tool get_rules) first. Call get_snapshot before every decision; amounts are " +
            "integer cents. Place orders with place_order (prices on the tick grid). In a manual-clock sandbox, " +
            "advance_clock moves world time so that auctions clear.",
        };
      }
      case "notifications/initialized":
      case "notifications/cancelled":
      case "notifications/roots/list_changed":
        return {};
      case "ping":
        return {};
      case "tools/list":
        return { tools: this.listTools() };
      case "tools/call":
        return this.callTool(params.name as string, (params.arguments as Record<string, unknown>) ?? {});
      case "resources/list":
        return { resources: this.resources() };
      case "resources/templates/list":
        return { resourceTemplates: [] };
      case "resources/read":
        return { contents: await this.readResource(params.uri as string) };
      default:
        throw new RpcError(-32601, `method not found: ${method}`);
    }
  }
}

export class RpcError extends Error {
  constructor(
    readonly code: number,
    message: string,
  ) {
    super(message);
  }
}
export { rulesText } from "./rules.js";
