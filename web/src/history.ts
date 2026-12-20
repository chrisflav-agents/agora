// Valuation history from the world's raw event log (`GET /worlds/{worldId}/events`, design
// §6.3.4): every `ValuationComputed` event is a valuation point with every AG's mark, BVPS, NAV and
// score. The log is public once a public world has ended; before that only admins read it, and the
// creator reads its sandboxes' logs at any time. Other callers get 403/404, which the pages show.

import { api, type ApiClient } from "./api/client";
import type { WorldEvent } from "./api/types";

export interface CompanyPoint {
  symbol: string;
  mark: number;
  bvps: number;
  nav: number;
  score: number;
  outstanding: number;
}

export interface RankPoint {
  rank: number | null;
  symbol: string;
  score: number;
  status: string;
  disqualified: boolean;
}

export interface ValuationPoint {
  seq: number;
  /** World time in ms. */
  asOf: number;
  companies: CompanyPoint[];
  leaderboard: RankPoint[];
}

const num = (v: unknown, d = 0): number => (typeof v === "number" && Number.isFinite(v) ? v : d);
const obj = (v: unknown): Record<string, unknown> => (typeof v === "object" && v !== null ? (v as Record<string, unknown>) : {});
const arr = (v: unknown): unknown[] => (Array.isArray(v) ? v : []);

/** The valuation point of a `ValuationComputed` event (engine encoding, design §5.5), else null. */
export function parseValuationEvent(e: WorldEvent): ValuationPoint | null {
  if (e.type !== "ValuationComputed") return null;
  const v = obj(obj(e.payload).valuation);
  const asOf = typeof v.asOf === "number" ? v.asOf : Date.parse(e.time);
  return {
    seq: e.seq,
    asOf,
    companies: arr(v.companies).map((c) => {
      const o = obj(c);
      return {
        symbol: String(o.symbol ?? ""),
        mark: num(o.mark),
        bvps: num(o.bvps),
        nav: num(o.nav),
        score: num(o.score, 10_000),
        outstanding: num(o.outstanding),
      };
    }),
    leaderboard: arr(v.leaderboard).map((c) => {
      const o = obj(c);
      return {
        rank: typeof o.rank === "number" ? o.rank : null,
        symbol: String(o.symbol ?? ""),
        score: num(o.score, 10_000),
        status: String(o.status ?? "active"),
        disqualified: o.disqualified === true,
      };
    }),
  };
}

/** Reads every `ValuationComputed` event of the log, page by page (the server filters by type), and
 * keeps the valuations. There is no page limit, so the latest points are never left out. */
export async function loadValuationHistory(worldId: string, signal: AbortSignal, client: ApiClient = api): Promise<ValuationPoint[]> {
  const limit = 5000;
  const out: ValuationPoint[] = [];
  let afterSeq = 0;
  for (;;) {
    const r = await client.get("/worlds/{worldId}/events", { path: { worldId }, query: { afterSeq, type: "ValuationComputed", limit }, signal });
    for (const e of r.data.items) {
      const p = parseValuationEvent(e);
      if (p) out.push(p);
    }
    const last = r.data.items[r.data.items.length - 1];
    // a filtered page shorter than `limit` is the last one
    if (!last || r.data.items.length < limit || last.seq >= r.data.lastSeq) break;
    afterSeq = last.seq;
  }
  return out;
}

/** Score series of the given symbols over the valuation points, for a line chart. */
export function scoreSeries(points: readonly ValuationPoint[], symbols: readonly string[]): { name: string; points: [number, number][] }[] {
  return symbols.map((symbol) => ({
    name: symbol,
    points: points.flatMap((p) => {
      const c = p.companies.find((x) => x.symbol === symbol);
      return c ? [[p.asOf, c.score] as [number, number]] : [];
    }),
  }));
}
