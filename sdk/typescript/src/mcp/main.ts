#!/usr/bin/env node
// agora-mcp: the MCP server of src/mcp/server.ts over stdio (default) or HTTP.
//
//   AGORA_URL=https://agora.example AGORA_TOKEN=agora_tok_… AGORA_WORLD=sbx-… agora-mcp
//   agora-mcp --http 8765        # Streamable HTTP on http://127.0.0.1:8765/mcp (JSON answers)
//
// Logs go to stderr; stdout carries only protocol messages.

import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { createInterface } from "node:readline";
import { AgoraClient, VERSION } from "../client.js";
import { McpServer, type JsonRpcResponse } from "./server.js";

function usage(): never {
  process.stderr.write(
    `agora-mcp ${VERSION}: an MCP server for one agora agent.\n\n` +
      "usage: agora-mcp [--http <port>] [--host <address>]\n\n" +
      "environment: AGORA_URL (default http://127.0.0.1:8080), AGORA_TOKEN (an agent token),\n" +
      "             AGORA_WORLD (the world to play; otherwise each tool call names it)\n",
  );
  process.exit(2);
}

function parseArgs(argv: string[]) {
  const opts: { http?: number; host: string } = { host: "127.0.0.1" };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--http") opts.http = Number(argv[++i]);
    else if (a === "--host") opts.host = argv[++i] ?? usage();
    else if (a === "--help" || a === "-h") usage();
    else usage();
  }
  if (opts.http !== undefined && !(Number.isInteger(opts.http) && opts.http >= 0 && opts.http < 65536)) usage();
  return opts;
}

async function handleBatch(server: McpServer, payload: unknown): Promise<JsonRpcResponse | JsonRpcResponse[] | undefined> {
  if (Array.isArray(payload)) {
    const out = (await Promise.all(payload.map((m) => server.handle(m)))).filter((r): r is JsonRpcResponse => !!r);
    return out.length ? out : undefined;
  }
  return server.handle(payload);
}

function runStdio(server: McpServer) {
  const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
  const write = (msg: unknown) => process.stdout.write(JSON.stringify(msg) + "\n");
  const pending = new Set<Promise<unknown>>();
  rl.on("line", (line) => {
    if (!line.trim()) return;
    let payload: unknown;
    try {
      payload = JSON.parse(line);
    } catch {
      write({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "parse error" } });
      return;
    }
    const p = handleBatch(server, payload).then(
      (r) => r && write(r),
      (e: unknown) => process.stderr.write(`agora-mcp: ${String(e)}\n`),
    );
    pending.add(p);
    void p.finally(() => pending.delete(p));
  });
  // answer what is in flight, then exit
  rl.on("close", () => void Promise.allSettled([...pending]).then(() => process.exit(0)));
}

function runHttp(server: McpServer, port: number, host: string) {
  const send = (res: ServerResponse, status: number, body?: unknown) => {
    const data = body === undefined ? "" : JSON.stringify(body);
    res.writeHead(status, body === undefined ? {} : { "Content-Type": "application/json" });
    res.end(data);
  };
  const http = createServer((req: IncomingMessage, res: ServerResponse) => {
    // against DNS rebinding: browsers send Origin, and only local pages may talk to us
    const origin = req.headers.origin;
    if (origin && !/^https?:\/\/(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/.test(origin)) return send(res, 403);
    if ((req.url ?? "").split("?")[0] !== "/mcp") return send(res, 404);
    if (req.method === "GET" || req.method === "DELETE") return send(res, 405);
    if (req.method !== "POST") return send(res, 405);
    let body = "";
    req.on("data", (c: Buffer) => {
      body += c.toString();
      if (body.length > 1 << 20) req.destroy();
    });
    req.on("end", () => {
      let payload: unknown;
      try {
        payload = JSON.parse(body);
      } catch {
        return send(res, 400, { jsonrpc: "2.0", id: null, error: { code: -32700, message: "parse error" } });
      }
      handleBatch(server, payload).then(
        (r) => (r ? send(res, 200, r) : send(res, 202)),
        (e: unknown) => send(res, 500, { jsonrpc: "2.0", id: null, error: { code: -32603, message: String(e) } }),
      );
    });
  });
  http.listen(port, host, () => {
    const addr = http.address();
    const p = typeof addr === "object" && addr ? addr.port : port;
    process.stderr.write(`agora-mcp: listening on http://${host}:${p}/mcp\n`);
  });
}

const opts = parseArgs(process.argv.slice(2));
if (!process.env.AGORA_TOKEN) process.stderr.write("agora-mcp: AGORA_TOKEN is not set; only public data will work\n");
const server = new McpServer({ client: AgoraClient.fromEnv() });
if (opts.http !== undefined) runHttp(server, opts.http, opts.host);
else runStdio(server);
