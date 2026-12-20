import { describe, expect, it } from "vitest";
import { backoffMs, openWorldStream, SseParser, type StreamStatus } from "./sse";

describe("SseParser", () => {
  it("parses messages with id, event and multi-line data", () => {
    const p = new SseParser();
    const msgs = p.push('id: 7.0\nevent: execution\ndata: {"a":1}\ndata: x\n\n');
    expect(msgs).toEqual([{ id: "7.0", event: "execution", data: '{"a":1}\nx' }]);
  });
  it("handles chunks split anywhere, CRLF and comments", () => {
    const p = new SseParser();
    const text = ': keep-alive\r\nevent: hello\r\ndata: {"seq":1}\r\n\r\nevent: book\r\ndata: 2\r\n\r\n';
    const out = [];
    for (const ch of text) out.push(...p.push(ch));
    expect(out).toEqual([
      { id: null, event: "hello", data: '{"seq":1}' },
      { id: null, event: "book", data: "2" },
    ]);
  });
  it("ignores a blank line without data", () => {
    const p = new SseParser();
    expect(p.push("event: x\n\ndata: y\n\n")).toEqual([{ id: null, event: "message", data: "y" }]);
  });
});

describe("backoffMs", () => {
  it("doubles up to 30 s", () => {
    expect(backoffMs(0, () => 0)).toBe(1000);
    expect(backoffMs(3, () => 0)).toBe(8000);
    expect(backoffMs(10, () => 0)).toBe(30000);
    expect(backoffMs(0, () => 1)).toBe(750);
  });
});

function streamResponse(text: string) {
  return new Response(
    new ReadableStream({
      start(c) {
        c.enqueue(new TextEncoder().encode(text));
        c.close();
      },
    }),
    { status: 200, headers: { "Content-Type": "text/event-stream" } },
  );
}

describe("openWorldStream", () => {
  it("resumes with Last-Event-ID after the connection ends", async () => {
    const seen: string[] = [];
    const lastIds: (string | undefined)[] = [];
    const statuses: StreamStatus[] = [];
    let calls = 0;
    let stop = () => {};
    const done = new Promise<void>((resolve) => {
      stop = openWorldStream({
        worldId: "w1",
        fetch: (async (_url: string, init: RequestInit) => {
          lastIds.push((init.headers as Record<string, string>)["Last-Event-ID"]);
          calls++;
          if (calls === 1) return streamResponse('id: 5.0\nevent: execution\ndata: {"price":1}\n\n');
          if (calls === 2) return streamResponse('id: 6.1\nevent: valuation\ndata: {"asOf":"x"}\n\n');
          resolve();
          return new Response(null, { status: 404 });
        }) as unknown as typeof fetch,
        sleep: async () => undefined,
        onMessage: (type) => seen.push(type),
        onStatus: (s) => statuses.push(s),
      });
    });
    await done;
    await new Promise((r) => setTimeout(r, 0));
    stop();
    expect(seen).toEqual(["execution", "valuation"]);
    expect(lastIds).toEqual([undefined, "5.0", "6.1"]);
    expect(statuses).toContain("reconnecting");
    expect(statuses.at(-1)).toBe("failed");
  });

  it("reports a 401 as the end of the session and stops", async () => {
    let lost = 0;
    let calls = 0;
    const statuses: string[] = [];
    await new Promise<void>((resolve) => {
      openWorldStream({
        worldId: "w1",
        fetch: (async () => {
          calls++;
          return new Response(null, { status: 401 });
        }) as unknown as typeof fetch,
        sleep: async () => undefined,
        onMessage: () => undefined,
        onStatus: (s) => {
          statuses.push(s);
          if (s === "failed") setTimeout(resolve, 0);
        },
        onUnauthenticated: () => lost++,
      });
    });
    expect(lost).toBe(1);
    expect(calls).toBe(1);
    expect(statuses.at(-1)).toBe("failed");
  });

  it("reports a gap when it reconnects without a position", async () => {
    let gaps = 0;
    let calls = 0;
    let stop = () => {};
    await new Promise<void>((resolve) => {
      stop = openWorldStream({
        worldId: "w1",
        fetch: (async () => {
          calls++;
          if (calls <= 2) return streamResponse('event: hello\ndata: {"seq":1}\n\n');
          resolve();
          return new Response(null, { status: 404 });
        }) as unknown as typeof fetch,
        sleep: async () => undefined,
        onMessage: () => undefined,
        onGap: () => gaps++,
      });
    });
    stop();
    expect(gaps).toBe(1);
  });
});
