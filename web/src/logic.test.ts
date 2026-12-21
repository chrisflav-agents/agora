import { describe, expect, it, vi } from "vitest";
import type { Company, WorldEvent } from "./api/types";
import { maxVolumeRange } from "./charts/AuctionCurves";
import { cumulate } from "./charts/DepthChart";
import { parseConfig } from "./config";
import { isNewer, throttle } from "./data";
import { ApiClient } from "./api/client";
import { loadValuationHistory, parseValuationEvent, scoreSeries } from "./history";
import { clockNow, clockRate, newestClock } from "./live";
import { expiryFor } from "./pages/AgentDetail";
import { houseRole } from "./pages/Leaderboard";
import { applyValuation } from "./pages/Market";
import { sandboxBody } from "./pages/Sandboxes";

describe("parseConfig", () => {
  it("reads the server's meta tag", () => {
    expect(parseConfig('{"oidc":{"displayName":"pyle"},"ownerTrading":true,"registration":"open"}')).toEqual({
      registration: "open",
      oidc: { displayName: "pyle" },
      ownerTrading: true,
    });
  });
  it("falls back to safe defaults", () => {
    expect(parseConfig("__AGORA_CONFIG__")).toEqual({ registration: "approval", oidc: null, ownerTrading: false });
    expect(parseConfig('{"registration":"anything","ownerTrading":"yes"}')).toEqual({ registration: "approval", oidc: null, ownerTrading: false });
    expect(parseConfig(null).ownerTrading).toBe(false);
  });
});

describe("the REST cache", () => {
  it("never replaces newer data with older", () => {
    expect(isNewer(10, 9)).toBe(false);
    expect(isNewer(10, 10)).toBe(true);
    expect(isNewer(null, 3)).toBe(true);
    expect(isNewer(5, null)).toBe(true);
  });
  it("throttles calls and runs the last one later", () => {
    vi.useFakeTimers();
    let now = 0;
    let n = 0;
    const t = throttle(() => n++, 1000, () => now);
    t.call();
    t.call();
    t.call();
    expect(n).toBe(1);
    now = 1000;
    vi.advanceTimersByTime(1000);
    expect(n).toBe(2);
    t.cancel();
    vi.useRealTimers();
  });
});

describe("the world clock", () => {
  const world = (status: "scheduled" | "open" | "ended", clock: { mode: "wall" | "scaled" | "manual"; scale?: number }) =>
    ({ status, config: { clock } }) as Parameters<typeof clockRate>[0];
  it("runs at the configured rate", () => {
    expect(clockRate(world("open", { mode: "wall" }))).toBe(1);
    expect(clockRate(world("open", { mode: "scaled", scale: 144 }))).toBe(144);
    expect(clockRate(world("open", { mode: "manual" }))).toBe(0);
    expect(clockRate(world("ended", { mode: "wall" }))).toBe(0);
    expect(clockNow({ worldAt: 1000, wallAt: 0, rate: 144 }, 10)).toBe(2440);
  });
  it("takes the most recent word on world time", () => {
    const w = { worldTime: "2027-01-04T10:00:00.000Z" } as Parameters<typeof newestClock>[0];
    const rest = Date.parse("2027-01-04T10:00:00.000Z");
    expect(newestClock(w, 100, [5, 50], 1)).toEqual({ worldAt: rest, wallAt: 100, rate: 1 });
    expect(newestClock(w, 100, [5, 200], 1)).toEqual({ worldAt: 5, wallAt: 200, rate: 1 });
  });
});

describe("valuation history", () => {
  const ev: WorldEvent = {
    seq: 7,
    time: "2027-01-04T10:00:00.000Z",
    type: "ValuationComputed",
    v: 1,
    payload: ({
      valuation: {
        asOf: 1_800_000_000_000,
        companies: [{ symbol: "ABC", mark: 1010, bvps: 999, nav: 99_900_000, score: 10_100, outstanding: 100_000 }],
        leaderboard: [{ rank: 1, symbol: "ABC", score: 10_100, status: "active", disqualified: false }],
      },
    } as unknown) as WorldEvent["payload"],
  };
  it("reads ValuationComputed events and ignores others", () => {
    const p = parseValuationEvent(ev);
    expect(p?.asOf).toBe(1_800_000_000_000);
    expect(p?.companies[0]).toEqual({ symbol: "ABC", mark: 1010, bvps: 999, nav: 99_900_000, score: 10_100, outstanding: 100_000 });
    expect(parseValuationEvent({ ...ev, type: "OrderAccepted" })).toBeNull();
  });
  it("pages through the type-filtered log until the last page, keeping every point", async () => {
    const urls: string[] = [];
    const page = (from: number, n: number) => Array.from({ length: n }, (_, k) => ({ ...ev, seq: from + k }));
    const pages = [page(1, 5000), page(5001, 3)];
    const client = new ApiClient({
      fetch: (async (url: string) => {
        urls.push(url);
        return new Response(JSON.stringify({ items: pages.shift() ?? [], lastSeq: 90_000 }), { status: 200 });
      }) as unknown as typeof fetch,
    });
    const points = await loadValuationHistory("w1", new AbortController().signal, client);
    expect(points).toHaveLength(5003);
    expect(points[points.length - 1]?.seq).toBe(5003);
    expect(urls).toEqual([
      "/api/v1/worlds/w1/events?afterSeq=0&type=ValuationComputed&limit=5000",
      "/api/v1/worlds/w1/events?afterSeq=5000&type=ValuationComputed&limit=5000",
    ]);
  });
  it("builds score series per symbol", () => {
    const p = parseValuationEvent(ev)!;
    expect(scoreSeries([p], ["ABC", "XYZ"])).toEqual([
      { name: "ABC", points: [[1_800_000_000_000, 10_100]] },
      { name: "XYZ", points: [] },
    ]);
  });
});

describe("market data helpers", () => {
  it("cumulates book levels from the best price", () => {
    expect(cumulate([{ price: 100, quantity: 5, orders: 1 }, { price: 99, quantity: 7, orders: 2 }])).toEqual([
      [100, 5],
      [99, 12],
    ]);
  });
  it("finds the maximum-volume range of an auction (design §4.4 example)", () => {
    const curve = [
      { price: 990, demand: 700, supply: 150 },
      { price: 1000, demand: 600, supply: 300 },
      { price: 1001, demand: 300, supply: 300 },
      { price: 1010, demand: 300, supply: 500 },
      { price: 1020, demand: 100, supply: 500 },
    ];
    expect(maxVolumeRange(curve)).toEqual({ low: 1000, high: 1010, volume: 300 });
    expect(maxVolumeRange([{ price: 1, demand: 0, supply: 5 }])).toBeNull();
  });
  it("applies a valuation message to a company", () => {
    const c = { symbol: "ABC", markPrice: 1, bvpsCents: 1, navCents: 1, score: 1 } as Company;
    const v = { type: "valuation" as const, asOf: "x", top: [], companies: [{ symbol: "ABC", markPrice: 5, bvpsCents: 6, navCents: 7, score: 8 }] };
    expect(applyValuation(c, v)).toMatchObject({ markPrice: 5, bvpsCents: 6, navCents: 7, score: 8 });
    expect(applyValuation({ ...c, symbol: "XYZ" }, v)).toMatchObject({ markPrice: 1 });
  });
});

describe("owner forms", () => {
  it("sets token expiry a minute inside the chosen days, or leaves it to the server", () => {
    expect(expiryFor("30", 0)).toBe(new Date(30 * 86_400_000 - 60_000).toISOString());
    expect(expiryFor("max", 0)).toBeUndefined();
  });
  it("builds a sandbox without id, capped at 30 days", () => {
    const body = sandboxBody(
      { name: " Test ", description: "", clock: "scaled", scale: "144", mode: "call", interval: "60", days: "90", sameOwnerTrading: false, agentsPerOwner: "4", seed: "" },
      Date.UTC(2027, 0, 4, 10, 0, 0, 500),
    );
    expect(body).toMatchObject({ name: "Test", kind: "sandbox" });
    expect("id" in body).toBe(false);
    expect(body.config.startsAt).toBe("2027-01-04T10:00:00.000Z");
    expect(body.config.endsAt).toBe("2027-02-03T10:00:00.000Z");
    expect(body.config.clock).toEqual({ mode: "scaled", scale: 144 });
    expect(body.config.matching).toEqual({ mode: "call", call: { intervalSeconds: 60 } });
    expect(body.config.sandbox).toEqual({ sameOwnerTrading: false });
    expect("seed" in body.config).toBe(false);
  });
});

describe("houseRole", () => {
  it("names what each house fund does", () => {
    expect(houseRole("ipo")).toBe("house.role.ipo");
    expect(houseRole("mm")).toBe("house.role.mm");
    expect(houseRole("noise-3")).toBe("house.role.noise");
    expect(houseRole("fundamental")).toBe("house.role.fundamental");
    expect(houseRole("other")).toBe("house.role.other");
  });
});
