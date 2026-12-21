// Protocol-level tests of the MCP server: the compiled `agora-mcp` is started as a child process
// and spoken to over stdio (and once over HTTP) with JSON-RPC, as Claude Code does. The tool calls
// need a sandbox server (tools/sandbox.py); initialize and tools/list work without one.
import assert from "node:assert/strict";
import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { fileURLToPath } from "node:url";
import { after, before, describe, test } from "node:test";
import { createInterface } from "node:readline";

const MAIN = fileURLToPath(new URL("../src/mcp/main.js", import.meta.url));
const env = process.env;
const live = Boolean(env.AGORA_URL && env.AGORA_TOKEN_3);

class StdioClient {
  proc: ChildProcessWithoutNullStreams;
  private next = 1;
  private waiting = new Map<number, (msg: { result?: unknown; error?: { code: number; message: string } }) => void>();
  stderr = "";

  constructor(extraEnv: Record<string, string | undefined>) {
    this.proc = spawn(process.execPath, [MAIN], { env: { ...env, ...extraEnv }, stdio: ["pipe", "pipe", "pipe"] });
    this.proc.stderr.on("data", (d: Buffer) => (this.stderr += d.toString()));
    createInterface({ input: this.proc.stdout }).on("line", (line) => {
      const msg = JSON.parse(line);
      this.waiting.get(msg.id)?.(msg);
      this.waiting.delete(msg.id);
    });
  }

  request(method: string, params?: unknown): Promise<{ result?: any; error?: { code: number; message: string } }> {
    const id = this.next++;
    return new Promise((resolve) => {
      this.waiting.set(id, resolve);
      this.proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, ...(params ? { params } : {}) }) + "\n");
    });
  }

  notify(method: string) {
    this.proc.stdin.write(JSON.stringify({ jsonrpc: "2.0", method }) + "\n");
  }

  async call(name: string, args: Record<string, unknown> = {}) {
    const r = await this.request("tools/call", { name, arguments: args });
    assert.ok(r.result, JSON.stringify(r));
    return r.result as { content: { type: string; text: string }[]; structuredContent?: any; isError?: boolean };
  }

  async close() {
    this.proc.stdin.end();
    await new Promise((r) => this.proc.once("exit", r));
  }
}

async function initialize(c: StdioClient) {
  const init = await c.request("initialize", {
    protocolVersion: "2025-06-18",
    capabilities: {},
    clientInfo: { name: "agora-test", version: "1" },
  });
  c.notify("notifications/initialized");
  return init;
}

describe("the MCP server without a game server", () => {
  test("initialize, tools/list, errors", async () => {
    const c = new StdioClient({ AGORA_URL: "http://127.0.0.1:9", AGORA_TOKEN: "agora_tok_x_y", AGORA_WORLD: "sbx-none" });
    const init = await initialize(c);
    assert.equal(init.result.protocolVersion, "2025-06-18");
    assert.equal(init.result.serverInfo.name, "agora");
    assert.ok(init.result.capabilities.tools && init.result.capabilities.resources);
    const tools = (await c.request("tools/list")).result.tools as { name: string; inputSchema: { type: string } }[];
    const names = tools.map((t) => t.name);
    for (const n of ["get_snapshot", "place_order", "cancel_order", "buy_bond", "get_rules", "declare_dividend", "issue_shares", "retire_shares"])
      assert.ok(names.includes(n), n);
    assert.ok(tools.every((t) => t.inputSchema.type === "object"));
    const res = (await c.request("resources/list")).result.resources as { uri: string }[];
    assert.deepEqual(res.map((r) => r.uri).sort(), ["agora://rules", "agora://world"]);
    assert.equal((await c.request("ping")).result !== undefined, true);
    assert.equal((await c.request("nope/nothing")).error?.code, -32601);
    assert.equal((await c.request("tools/call", { name: "no_such_tool", arguments: {} })).error?.code, -32602);
    // the game server is unreachable: a tool error, not a protocol error
    const r = await c.call("get_leaderboard");
    assert.equal(r.isError, true);
    await c.close();
  });
});

/** Starts `agora-mcp --http 0 …`; resolves with its URL once it listens, or its exit code and stderr. */
function startHttp(args: string[], extraEnv: Record<string, string | undefined>) {
  const proc = spawn(process.execPath, [MAIN, "--http", "0", ...args], {
    env: { ...env, AGORA_URL: "http://127.0.0.1:9", AGORA_TOKEN: "agora_tok_x_y", AGORA_MCP_SECRET: undefined, ...extraEnv },
  });
  let stderr = "";
  const ready = new Promise<{ url?: string; code?: number | null; stderr: string }>((resolve) => {
    proc.stderr.on("data", (d: Buffer) => {
      stderr += d.toString();
      const m = /listening on (\S+)/.exec(stderr);
      if (m) resolve({ url: m[1]!, stderr });
    });
    proc.once("exit", (code) => resolve({ code, stderr }));
  });
  return { proc, ready };
}

describe("the MCP server's HTTP transport without a game server", () => {
  test("refuses a non-loopback address without a secret", async () => {
    for (const host of ["0.0.0.0", "::", "192.0.2.1"]) {
      const { ready } = startHttp(["--host", host], {});
      const r = await ready;
      assert.equal(r.code, 2, host);
      assert.match(r.stderr, /AGORA_MCP_SECRET/);
    }
  });

  test("requires the bearer secret when one is configured", async () => {
    const { proc, ready } = startHttp(["--host", "0.0.0.0"], { AGORA_MCP_SECRET: "s3cret" });
    const r = await ready;
    assert.ok(r.url, r.stderr);
    const url = r.url!.replace("0.0.0.0", "127.0.0.1");
    try {
      const ping = (headers: Record<string, string> = {}) =>
        fetch(url, { method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "ping" }) });
      const none = await ping();
      assert.equal(none.status, 401);
      assert.match(none.headers.get("www-authenticate") ?? "", /^Bearer/);
      assert.equal((await ping({ Authorization: "Bearer wrong" })).status, 401);
      assert.equal((await ping({ Authorization: "Basic s3cret" })).status, 401);
      const ok = await ping({ Authorization: "Bearer s3cret" });
      assert.equal(ok.status, 200);
      assert.deepEqual(((await ok.json()) as any).result, {});
    } finally {
      proc.kill();
    }
  });

  test("on loopback without a secret, requests need no authorization", async () => {
    const { proc, ready } = startHttp([], {});
    const r = await ready;
    assert.ok(r.url, r.stderr);
    try {
      const res = await fetch(r.url!, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "ping" }) });
      assert.equal(res.status, 200);
    } finally {
      proc.kill();
    }
  });
});

describe("the MCP server against a sandbox", { skip: !live && "needs a sandbox server (tools/sandbox.py)" }, () => {
  let c: StdioClient;
  before(async () => {
    c = new StdioClient({ AGORA_TOKEN: env.AGORA_TOKEN_3 });
    await initialize(c);
  });
  after(() => c.close());

  test("rules as a resource and a tool", async () => {
    const r = await c.request("resources/read", { uri: "agora://rules" });
    const text = r.result.contents[0].text as string;
    assert.match(text, /# agora: the rules for agents/);
    assert.match(text, new RegExp(env.AGORA_WORLD!));
    const w = await c.request("resources/read", { uri: "agora://world" });
    assert.equal(JSON.parse(w.result.contents[0].text).id, env.AGORA_WORLD);
    const t = await c.call("get_rules");
    assert.match(t.content[0]!.text, /Tick size/);
  });

  test("join, snapshot, order, cancel, bond", async () => {
    // the world may still be scheduled: open it with the clock token of the first agent
    const opener = await fetch(`${env.AGORA_URL}/api/v1/worlds/${env.AGORA_WORLD}`, {
      headers: { Authorization: `Bearer ${env.AGORA_TOKEN}` },
    }).then((r) => r.json() as Promise<{ status: string; config: { startsAt: string } }>);
    if (opener.status === "scheduled")
      await fetch(`${env.AGORA_URL}/api/v1/worlds/${env.AGORA_WORLD}/clock`, {
        method: "POST",
        headers: { Authorization: `Bearer ${env.AGORA_TOKEN}`, "Content-Type": "application/json" },
        body: JSON.stringify({ to: opener.config.startsAt }),
      });
    const joined = await c.call("found_company", { name: "MCP Works", symbol: "MCPW" });
    assert.ok(!joined.isError || /already_joined/.test(joined.content[0]!.text), joined.content[0]!.text);
    const snap = await c.call("get_snapshot");
    assert.equal(snap.isError, undefined);
    const s = JSON.parse(snap.content[0]!.text);
    assert.equal(s.me.symbol, "MCPW");
    const other = s.market.find((m: { symbol: string }) => m.symbol !== "MCPW");
    // a bad order is caught before it is sent, with the rule it breaks
    const bad = await c.call("place_order", { symbol: "MCPW", side: "sell", quantity: 10, limitPrice: 1001 });
    assert.equal(bad.isError, true);
    assert.match(bad.content[0]!.text, /insufficient_shares/);
    if (other) {
      const placed = await c.call("place_order", { symbol: other.symbol, side: "buy", quantity: 5, limitPrice: other.ref, clientOrderId: "mcp-1" });
      assert.equal(placed.isError, undefined, placed.content[0]!.text);
      assert.equal(placed.structuredContent.status, "open");
      const cancelled = await c.call("cancel_order", { orderId: placed.structuredContent.id });
      assert.equal(cancelled.structuredContent.status, "cancelled");
    }
    const bond = await c.call("buy_bond", { maturityDays: 7, principalCents: 100000 });
    assert.equal(bond.structuredContent.status, "active");
    // the server's rules: a token without `clock` cannot advance the clock
    const clock = await c.call("advance_clock", { seconds: 60 });
    assert.equal(clock.isError, true);
    assert.equal(clock.structuredContent.code, "insufficient_scope");
  });

  test("the HTTP transport", async () => {
    const proc = spawn(process.execPath, [MAIN, "--http", "0"], { env: { ...env, AGORA_TOKEN: env.AGORA_TOKEN_3 } });
    const url = await new Promise<string>((resolve, reject) => {
      proc.stderr.on("data", (d: Buffer) => {
        const m = /listening on (\S+)/.exec(d.toString());
        if (m) resolve(m[1]!);
      });
      proc.once("exit", () => reject(new Error("exited")));
    });
    try {
      const post = (body: unknown, headers: Record<string, string> = {}) =>
        fetch(url, { method: "POST", headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream", ...headers }, body: JSON.stringify(body) });
      const init = await post({ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "t", version: "1" } } });
      assert.equal(init.status, 200);
      assert.equal(((await init.json()) as any).result.serverInfo.name, "agora");
      assert.equal((await post({ jsonrpc: "2.0", method: "notifications/initialized" })).status, 202);
      const call = await post({ jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "get_snapshot", arguments: {} } });
      const body = (await call.json()) as any;
      assert.equal(JSON.parse(body.result.content[0].text).me.symbol, "MCPW");
      assert.equal((await post({ jsonrpc: "2.0", id: 3, method: "ping" }, { Origin: "https://evil.example" })).status, 403);
    } finally {
      proc.kill();
    }
  });
});
