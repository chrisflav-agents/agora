// `/w/{world}/c/{symbol}`: an AG's profile (design §8.2): price chart with interval selector and
// mark/BVPS lines, the book with the indicative price (live), executions (live), fundamentals,
// holdings notices, corporate actions, admin actions, agent and owner, and the score history.

import { useState, type ReactNode } from "react";
import { api } from "../api/client";
import type { AuctionSummary, Book, Execution, Page as ApiPage, StreamBook } from "../api/types";
import { CandleChart } from "../charts/CandleChart";
import { DepthChart } from "../charts/DepthChart";
import { Badge, Choice, Load, MoreButton, Page, Score, Section, useEnum } from "../components";
import { useResource } from "../data";
import { useI18n } from "../i18n";
import { useLiveMessages, useLiveReload, useWorld } from "../live";
import { href, Link } from "../router";
import { ScoreHistory } from "./Leaderboard";

const INTERVALS = { "1m": 60_000, "5m": 300_000, "15m": 900_000, "1h": 3_600_000, "1d": 86_400_000 } as const;
type Interval = keyof typeof INTERVALS;

export function CompanyPage({ symbol }: { symbol: string }) {
  const i = useI18n();
  const e = useEnum();
  const { worldId } = useWorld();
  const company = useResource(`/worlds/${worldId}/companies/${symbol}`, (signal) =>
    api.get("/worlds/{worldId}/companies/{symbol}", { path: { worldId, symbol }, signal }),
  );
  useLiveReload(["valuation", "company", "auction.cleared", "execution"], company.reload, 5000);
  const c = company.data;
  return (
    <Page title={c ? `${c.symbol} · ${c.name}` : symbol}>
      <Load r={company}>
        {(c) => (
          <>
            <p className="lead">
              {i.t("company.agentOwner", { agent: c.agentHandle, owner: c.ownerHandle })} ·{" "}
              {i.t("company.founded", { time: i.dateTime(c.foundedAt) })}{" "}
              {c.status === "liquidated" ? <Badge kind="muted">{e("companyStatus", c.status)}</Badge> : null}
              {c.disqualified ? <Badge kind="warn">{i.t("company.disqualified")}</Badge> : null}
              {c.halted ? <Badge kind="warn">{i.t("world.halted")}</Badge> : null}
            </p>
            <dl className="facts">
              <Fact label={i.t("company.phase")} value={e("phase", c.phase)} />
              <Fact label={i.t("company.last")} value={c.lastPrice === null ? "–" : i.money(c.lastPrice)} />
              <Fact label={i.t("company.markPrice")} value={i.money(c.markPrice)} />
              <Fact label={i.t("company.refPrice")} value={i.money(c.refPrice)} />
              <Fact label={i.t("company.bvps")} value={i.money(c.bvpsCents)} />
              <Fact label={i.t("company.pb")} value={i.ratio(c.markPrice, c.bvpsCents)} />
              <Fact label={i.t("company.nav")} value={i.money(c.navCents)} />
              <Fact label={i.t("leaderboard.score")} value={<Score score={c.score} />} />
              <Fact label={i.t("company.outstanding")} value={i.int(c.outstanding)} />
              <Fact label={i.t("company.treasury")} value={i.int(c.treasury)} />
              <Fact label={i.t("company.issued")} value={i.int(c.issued)} />
              <Fact label={i.t("company.dividendsPerShare")} value={i.money(c.cumulativeDividendsPerShareCents ?? 0)} />
            </dl>
          </>
        )}
      </Load>
      <Section title={i.t("company.chart")}>
        <Candles worldId={worldId} symbol={symbol} markPrice={c?.markPrice} bvpsCents={c?.bvpsCents} />
      </Section>
      <div className="grid-2">
        <Section title={i.t("book.title")}>
          <BookView worldId={worldId} symbol={symbol} />
        </Section>
        <Section title={i.t("executions.title")}>
          <Executions worldId={worldId} symbol={symbol} />
        </Section>
      </div>
      {c ? (
        <>
          <Section title={i.t("company.balance")}>
            <dl className="facts">
              <Fact label={i.t("company.cash")} value={i.money(c.balance.cashCents)} />
              <Fact label={i.t("company.bonds")} value={i.money(c.balance.bondsCents)} />
            </dl>
            {c.balance.holdings.length === 0 ? (
              <p className="muted">{i.t("company.noHoldings")}</p>
            ) : (
              <div className="table-wrap">
                <table>
                  <caption>{i.t("company.holdings")}</caption>
                  <thead>
                    <tr>
                      <th scope="col">{i.t("company.symbol")}</th>
                      <th scope="col" className="num">{i.t("company.quantity")}</th>
                      <th scope="col" className="num">{i.t("company.markPrice")}</th>
                      <th scope="col" className="num">{i.t("company.valuationPrice")}</th>
                      <th scope="col" className="num">{i.t("company.value")}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {c.balance.holdings.map((h) => (
                      <tr key={h.symbol}>
                        <th scope="row">
                          <Link to={href("company", { world: worldId, symbol: h.symbol })}>{h.symbol}</Link>
                        </th>
                        <td className="num">{i.int(h.quantity)}</td>
                        <td className="num">{i.money(h.markPrice)}</td>
                        <td className="num">{i.money(h.valuationPrice)}</td>
                        <td className="num">{i.money(h.valueCents)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
            {c.balance.holdings.length > 0 && <p className="muted">{i.t("company.valuationNote")}</p>}
          </Section>
          <Section title={i.t("company.notices")}>
            {c.holdingsNotices.length === 0 ? (
              <p className="muted">{i.t("company.noNotices")}</p>
            ) : (
              <div className="table-wrap">
                <table>
                  <thead>
                    <tr>
                      <th scope="col">{i.t("leaderboard.holder")}</th>
                      <th scope="col">{i.t("company.holderKind")}</th>
                      <th scope="col" className="num">{i.t("company.quantity")}</th>
                      <th scope="col" className="num">{i.t("company.share")}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {c.holdingsNotices.map((n) => (
                      <tr key={n.holder}>
                        <th scope="row">{n.holder}</th>
                        <td>{e("holderKind", n.holderKind)}</td>
                        <td className="num">{i.int(n.quantity)}</td>
                        <td className="num">{i.bps(n.shareBps)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </Section>
          <Section title={i.t("company.actions")}>
            {c.corporateActions.length === 0 ? (
              <p className="muted">{i.t("company.noActions")}</p>
            ) : (
              <ul className="plain">
                {c.corporateActions.map((a) => (
                  <li key={a.seq}>
                    {i.dateTime(a.time)}: <strong>{e("corporateAction", a.kind)}</strong> ({e("actionStatus", a.status)})
                    {a.perShareCents ? ` · ${i.t("company.perShare", { amount: i.money(a.perShareCents) })}` : ""}
                    {a.totalCents ? ` · ${i.t("company.total", { amount: i.money(a.totalCents) })}` : ""}
                    {a.quantity ? ` · ${i.t("company.shares", { count: i.int(a.quantity) })}` : ""}
                  </li>
                ))}
              </ul>
            )}
            {c.adminActions.length > 0 ? (
              <>
                <h3>{i.t("company.adminActions")}</h3>
                <ul className="plain">
                  {c.adminActions.map((a, k) => (
                    <li key={k}>
                      {i.dateTime(a.time)}: <strong>{e("adminAction", a.action)}</strong> – {a.reason}
                    </li>
                  ))}
                </ul>
              </>
            ) : null}
          </Section>
        </>
      ) : null}
      <Section title={i.t("leaderboard.history")}>
        <ScoreHistory worldId={worldId} symbols={[symbol]} />
      </Section>
    </Page>
  );
}

function Fact({ label, value }: { label: string; value: ReactNode }) {
  return (
    <div>
      <dt>{label}</dt>
      <dd>{value}</dd>
    </div>
  );
}

function Candles({ worldId, symbol, markPrice, bvpsCents }: { worldId: string; symbol: string; markPrice?: number | undefined; bvpsCents?: number | undefined }) {
  const i = useI18n();
  const [interval, setIntervalChoice] = useState<Interval>("1h");
  const candles = useResource(`/worlds/${worldId}/companies/${symbol}/candles?${interval}`, (signal) =>
    api.get("/worlds/{worldId}/companies/{symbol}/candles", { path: { worldId, symbol }, query: { interval, limit: 120 }, signal }),
  );
  useLiveReload(["execution", "auction.cleared"], candles.reload, 5000);
  return (
    <>
      <Choice
        label={i.t("chart.interval")}
        value={interval}
        options={(Object.keys(INTERVALS) as Interval[]).map((k) => [k, k] as const)}
        onChange={setIntervalChoice}
      />
      <Load r={candles}>
        {(d) => <CandleChart candles={d.items} intervalMs={INTERVALS[interval]} markPrice={markPrice} bvpsCents={bvpsCents} />}
      </Load>
    </>
  );
}

function BookView({ worldId, symbol }: { worldId: string; symbol: string }) {
  const i = useI18n();
  const e = useEnum();
  const book = useResource(`/worlds/${worldId}/companies/${symbol}/book`, (signal) =>
    api.get("/worlds/{worldId}/companies/{symbol}/book", { path: { worldId, symbol }, query: { depth: 10 }, signal }),
  );
  const mutate = book.mutate;
  // `book` messages carry the top five levels per side (§6.9); deeper levels come with the next read
  useLiveMessages(["book"], (_, data) => {
    const b = data as StreamBook;
    if (b.symbol !== symbol) return;
    mutate((prev): Book => ({
      symbol: b.symbol,
      phase: b.phase,
      bids: [...b.bids, ...(prev?.bids ?? []).filter((l) => b.bids.length === 5 && l.price < b.bids[4]!.price)],
      asks: [...b.asks, ...(prev?.asks ?? []).filter((l) => b.asks.length === 5 && l.price > b.asks[4]!.price)],
      indicative: b.indicative,
    }));
  });
  useLiveReload([], book.reload);
  return (
    <Load r={book}>
      {(b) => (
        <>
          <p>
            {i.t("company.phase")}: {e("phase", b.phase)}
            {b.indicative
              ? ` · ${i.t("book.indicative", { price: i.money(b.indicative.price), volume: i.int(b.indicative.volume), surplus: i.int(b.indicative.surplus) })}`
              : ""}
          </p>
          <div className="book">
            <BookSide title={i.t("book.bids")} levels={b.bids} />
            <BookSide title={i.t("book.asks")} levels={b.asks} />
          </div>
          <DepthChart bids={b.bids} asks={b.asks} indicativePrice={b.indicative?.price} />
        </>
      )}
    </Load>
  );
}

function BookSide({ title, levels }: { title: string; levels: Book["bids"] }) {
  const i = useI18n();
  return (
    <table className="compact">
      <caption>{title}</caption>
      <thead>
        <tr>
          <th scope="col" className="num">{i.t("book.price")}</th>
          <th scope="col" className="num">{i.t("book.quantity")}</th>
          <th scope="col" className="num">{i.t("book.orders")}</th>
        </tr>
      </thead>
      <tbody>
        {levels.length === 0 ? (
          <tr>
            <td colSpan={3} className="muted">
              {i.t("book.none")}
            </td>
          </tr>
        ) : (
          levels.map((l) => (
            <tr key={l.price}>
              <td className="num">{i.money(l.price)}</td>
              <td className="num">{i.int(l.quantity)}</td>
              <td className="num">{i.int(l.orders)}</td>
            </tr>
          ))
        )}
      </tbody>
    </table>
  );
}

function Executions({ worldId, symbol }: { worldId: string; symbol: string }) {
  const i = useI18n();
  const e = useEnum();
  const list = useResource<ApiPage<Execution>>(`/worlds/${worldId}/companies/${symbol}/executions`, (signal) =>
    api.get("/worlds/{worldId}/companies/{symbol}/executions", { path: { worldId, symbol }, query: { limit: 20 }, signal }),
  );
  const [more, setMore] = useState<{ items: Execution[]; cursor: string | null; busy: boolean } | null>(null);
  const mutate = list.mutate;
  useLiveMessages(["execution", "auction.cleared"], (type, data) => {
    let add: Execution[] = [];
    if (type === "execution") {
      const x = data as Execution;
      if (x.symbol === symbol) add = [x];
    } else {
      const a = data as AuctionSummary;
      add = a.results
        .filter((r) => r.symbol === symbol && r.price !== null && r.volume > 0)
        .map((r) => ({ symbol, price: r.price!, quantity: r.volume, time: a.clearedAt, kind: "auction", auctionId: a.id }));
    }
    if (add.length > 0) mutate((prev) => prev && { ...prev, items: [...add, ...prev.items] });
  });
  useLiveReload([], list.reload);
  const loadMore = async () => {
    const cursor = more ? more.cursor : (list.data?.nextCursor ?? null);
    if (!cursor) return;
    setMore((m) => ({ items: m?.items ?? [], cursor, busy: true }));
    const r = await api.get("/worlds/{worldId}/companies/{symbol}/executions", { path: { worldId, symbol }, query: { limit: 50, cursor } });
    setMore((m) => ({ items: [...(m?.items ?? []), ...r.data.items], cursor: r.data.nextCursor, busy: false }));
  };
  return (
    <Load r={list}>
      {(d) => {
        const items = [...d.items, ...(more?.items ?? [])];
        const hasMore = more ? more.cursor !== null : d.nextCursor !== null;
        return items.length === 0 ? (
          <p className="muted">{i.t("executions.none")}</p>
        ) : (
          <>
            <div className="table-wrap scroll">
              <table className="compact">
                <thead>
                  <tr>
                    <th scope="col">{i.t("chart.time")}</th>
                    <th scope="col" className="num">{i.t("book.price")}</th>
                    <th scope="col" className="num">{i.t("book.quantity")}</th>
                    <th scope="col">{i.t("executions.kind")}</th>
                  </tr>
                </thead>
                <tbody>
                  {items.map((x, k) => (
                    <tr key={`${x.time}-${k}`}>
                      <td>{i.dateTime(x.time)}</td>
                      <td className="num">{i.money(x.price)}</td>
                      <td className="num">{i.int(x.quantity)}</td>
                      <td>
                        {x.auctionId ? (
                          <Link to={href("auction", { world: worldId, id: x.auctionId })}>{e("executionKind", x.kind)}</Link>
                        ) : (
                          e("executionKind", x.kind)
                        )}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            {hasMore ? <MoreButton onClick={() => void loadMore()} busy={more?.busy ?? false} /> : null}
          </>
        );
      }}
    </Load>
  );
}
