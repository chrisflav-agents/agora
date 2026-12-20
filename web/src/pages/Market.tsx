// `/w/{world}`: the market overview (design §8.2): all AGs with prices, change, mark, BVPS, P/B,
// volume and a sparkline, the next auction or the trading phase, the top 10 of the leaderboard and
// a ticker of executions as they happen.

import { useEffect, useRef, useState } from "react";
import { api } from "../api/client";
import type { AuctionSummary, Company, Execution, StreamValuation } from "../api/types";
import { Sparkline } from "../charts/Sparkline";
import { Badge, Change, Load, Page, Section, useEnum } from "../components";
import { AuctionCountdown } from "../countdown";
import { useResource } from "../data";
import { useI18n } from "../i18n";
import { useLiveMessages, useLiveReload, useWorld } from "../live";
import { href, Link } from "../router";
import { LeaderboardTable } from "./Leaderboard";

export function MarketPage() {
  const i = useI18n();
  const { worldId, world, live } = useWorld();
  const companies = useResource(`/worlds/${worldId}/companies`, (signal) =>
    api.get("/worlds/{worldId}/companies", { path: { worldId }, signal }),
  );
  const leaderboard = useResource(`/worlds/${worldId}/leaderboard`, (signal) =>
    api.get("/worlds/{worldId}/leaderboard", { path: { worldId }, signal }),
  );
  useLiveReload(["execution", "auction.cleared", "company", "phase", "world.status"], companies.reload);
  useLiveReload(["valuation", "company"], leaderboard.reload);
  // valuation points carry the new marks, BVPS and scores: show them at once
  const mutate = companies.mutate;
  useLiveMessages(["valuation"], (_, data) => {
    const v = data as StreamValuation;
    mutate((prev) => prev && { items: prev.items.map((c) => applyValuation(c, v)) });
  });
  const w = world.data;

  return (
    <Page title={w?.name ?? worldId}>
      {w?.description ? <p className="lead">{w.description}</p> : null}
      <div className="grid-2">
        <div>
          {w?.schedule.nextAuction ? (
            <AuctionCountdown next={w.schedule.nextAuction} clock={live.clock} />
          ) : w?.schedule.phases?.phase ? (
            <PhaseLine phase={w.schedule.phases.phase} next={w.schedule.phases.nextPhase} at={w.schedule.phases.nextPhaseAt} />
          ) : null}
          {w ? (
            <p className="muted">
              {i.t("world.worldTime")}: {i.dateTime(w.worldTime)} · {i.t("world.ends")}: {i.dateTime(w.config.endsAt)}
            </p>
          ) : null}
        </div>
        <Ticker />
      </div>
      <Section title={i.t("market.companies")}>
        <Load r={companies}>{(d) => <CompanyTable worldId={worldId} items={d.items} />}</Load>
      </Section>
      <Section title={i.t("market.top10")}>
        <Load r={leaderboard}>
          {(d) => (
            <>
              <LeaderboardTable worldId={worldId} entries={d.entries.slice(0, 10)} />
              <p>
                <Link to={href("leaderboard", { world: worldId })}>{i.t("market.fullLeaderboard")}</Link>
              </p>
            </>
          )}
        </Load>
      </Section>
    </Page>
  );
}

export function applyValuation(c: Company, v: StreamValuation): Company {
  const n = v.companies.find((x) => x.symbol === c.symbol);
  return n ? { ...c, markPrice: n.markPrice, bvpsCents: n.bvpsCents, navCents: n.navCents, score: n.score } : c;
}

function PhaseLine({ phase, next, at }: { phase: string; next?: string | undefined; at?: string | undefined }) {
  const i = useI18n();
  const e = useEnum();
  return (
    <p>
      {i.t("market.phase")}: <strong>{e("phase", phase)}</strong>
      {next && at ? ` · ${i.t("market.nextPhase", { phase: e("phase", next), time: i.dateTime(at) })}` : null}
    </p>
  );
}

function CompanyTable({ worldId, items }: { worldId: string; items: readonly Company[] }) {
  const i = useI18n();
  const e = useEnum();
  const sparks = useSparklines(worldId, items.map((c) => c.symbol));
  if (items.length === 0) return <p className="muted">{i.t("market.noCompanies")}</p>;
  return (
    <div className="table-wrap">
      <table>
        <thead>
          <tr>
            <th scope="col">{i.t("company.symbol")}</th>
            <th scope="col">{i.t("company.name")}</th>
            <th scope="col" className="num">
              {i.t("company.last")}
            </th>
            <th scope="col" className="num">
              {i.t("company.change24h")}
            </th>
            <th scope="col" className="num">
              {i.t("company.markPrice")}
            </th>
            <th scope="col" className="num">
              {i.t("company.bvps")}
            </th>
            <th scope="col" className="num">
              <abbr title={i.t("company.pbLong")}>{i.t("company.pb")}</abbr>
            </th>
            <th scope="col" className="num">
              {i.t("company.volume24h")}
            </th>
            <th scope="col">
              <span className="sr-only">{i.t("market.trend")}</span>
            </th>
          </tr>
        </thead>
        <tbody>
          {items.map((c) => (
            <tr key={c.symbol} className={c.status === "liquidated" ? "muted" : undefined}>
              <th scope="row">
                <Link to={href("company", { world: worldId, symbol: c.symbol })}>{c.symbol}</Link>
              </th>
              <td>
                {c.name}{" "}
                {c.status === "liquidated" ? <Badge kind="muted">{e("companyStatus", c.status)}</Badge> : null}
                {c.disqualified ? <Badge kind="warn">{i.t("company.disqualified")}</Badge> : null}
                {c.halted ? <Badge kind="warn">{i.t("world.halted")}</Badge> : null}
                {c.phase === "volatilityAuction" ? <Badge kind="warn">{e("phase", c.phase)}</Badge> : null}
              </td>
              <td className="num">{c.lastPrice === null ? "–" : i.money(c.lastPrice)}</td>
              <td className="num">
                <Change bps={c.change24hBps} />
              </td>
              <td className="num">{i.money(c.markPrice)}</td>
              <td className="num">{i.money(c.bvpsCents)}</td>
              <td className="num">{i.ratio(c.markPrice, c.bvpsCents)}</td>
              <td className="num">{i.int(c.volume24h ?? 0)}</td>
              <td>
                <Sparkline values={sparks[c.symbol] ?? []} />
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

/** The last 24 hourly closes of every symbol, fetched a few at a time (rate limits, §6.8). */
function useSparklines(worldId: string, symbols: readonly string[]): Record<string, number[]> {
  const [data, setData] = useState<Record<string, number[]>>({});
  const key = symbols.join(",");
  useEffect(() => {
    const ctl = new AbortController();
    const queue = key ? key.split(",") : [];
    const worker = async () => {
      for (let symbol = queue.shift(); symbol !== undefined && !ctl.signal.aborted; symbol = queue.shift()) {
        try {
          const r = await api.get("/worlds/{worldId}/companies/{symbol}/candles", {
            path: { worldId, symbol },
            query: { interval: "1h", limit: 24 },
            signal: ctl.signal,
          });
          const closes = r.data.items.map((c) => c.close);
          setData((d) => ({ ...d, [symbol!]: closes }));
        } catch {
          // a sparkline is decoration; the table works without it
        }
      }
    };
    void Promise.all([worker(), worker(), worker()]);
    return () => ctl.abort();
  }, [worldId, key]);
  return data;
}

interface Tick {
  key: string;
  symbol: string;
  price: number;
  quantity: number;
  time: string;
  auction: boolean;
}

/** The latest executions from the live stream, with a throttled announcement (§8.6). */
function Ticker() {
  const i = useI18n();
  const { worldId } = useWorld();
  const [ticks, setTicks] = useState<Tick[]>([]);
  const [announcement, setAnnouncement] = useState("");
  const pending = useRef(0);
  const counter = useRef(0);
  useLiveMessages(["execution", "auction.cleared"], (type, data) => {
    const add: Tick[] = [];
    if (type === "execution") {
      const x = data as Execution;
      add.push({ key: `x${counter.current++}`, symbol: x.symbol, price: x.price, quantity: x.quantity, time: x.time, auction: false });
    } else {
      const a = data as AuctionSummary;
      for (const r of a.results) {
        if (r.price !== null && r.volume > 0) {
          add.push({ key: `x${counter.current++}`, symbol: r.symbol, price: r.price, quantity: r.volume, time: a.clearedAt, auction: true });
        }
      }
    }
    pending.current += add.length;
    setTicks((t) => [...add.reverse(), ...t].slice(0, 12));
  });
  useEffect(() => {
    const id = setInterval(() => {
      if (pending.current > 0) {
        setAnnouncement(i.t("ticker.announce", { count: pending.current }));
        pending.current = 0;
      }
    }, 15_000);
    return () => clearInterval(id);
  }, [i]);
  return (
    <section className="ticker" aria-labelledby="ticker-h">
      <h2 id="ticker-h">{i.t("ticker.title")}</h2>
      <p className="sr-only" role="status">
        {announcement}
      </p>
      {ticks.length === 0 ? (
        <p className="muted">{i.t("ticker.waiting")}</p>
      ) : (
        <ul className="ticker-list">
          {ticks.map((x) => (
            <li key={x.key}>
              <Link to={href("company", { world: worldId, symbol: x.symbol })}>{x.symbol}</Link> {i.int(x.quantity)} @{" "}
              {i.money(x.price)} <span className="muted">{i.time(x.time)}</span>
              {x.auction ? <span className="muted"> · {i.t("ticker.auction")}</span> : null}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
