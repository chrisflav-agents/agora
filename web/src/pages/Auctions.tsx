// `/w/{world}/auctions`: the auction history, and `/w/{world}/auctions/{id}`: the replay of one
// round (design §8.2, §4.4, §4.5): per symbol the supply and demand curves, the range of maximum
// volume, the surplus, the chosen price and the step that decided it, and the anonymous pro-rata
// allocation per price level.

import { useState } from "react";
import { api } from "../api/client";
import type { AuctionInstrument, AuctionLevel, AuctionSummary } from "../api/types";
import { AuctionCurves, maxVolumeRange } from "../charts/AuctionCurves";
import { Load, MoreButton, Page, Section, Select, useEnum } from "../components";
import { useResource } from "../data";
import { useI18n } from "../i18n";
import { useLiveReload, useWorld } from "../live";
import { href, Link } from "../router";

export function AuctionsPage() {
  const i = useI18n();
  const e = useEnum();
  const { worldId } = useWorld();
  const [symbol, setSymbol] = useState("");
  const companies = useResource(`/worlds/${worldId}/companies`, (signal) =>
    api.get("/worlds/{worldId}/companies", { path: { worldId }, signal }),
  );
  const list = useResource(`/worlds/${worldId}/auctions?${symbol}`, (signal) =>
    api.get("/worlds/{worldId}/auctions", { path: { worldId }, query: { limit: 50, symbol: symbol || undefined }, signal }),
  );
  useLiveReload(["auction.cleared"], list.reload);
  const [more, setMore] = useState<{ key: string; items: AuctionSummary[]; cursor: string | null; busy: boolean } | null>(null);
  const moreFor = more?.key === symbol ? more : null;
  const loadMore = async () => {
    const cursor = moreFor ? moreFor.cursor : (list.data?.nextCursor ?? null);
    if (!cursor) return;
    setMore({ key: symbol, items: moreFor?.items ?? [], cursor, busy: true });
    const r = await api.get("/worlds/{worldId}/auctions", { path: { worldId }, query: { limit: 50, cursor, symbol: symbol || undefined } });
    setMore({ key: symbol, items: [...(moreFor?.items ?? []), ...r.data.items], cursor: r.data.nextCursor, busy: false });
  };
  return (
    <Page title={i.t("auctions.title")}>
      <Select
        label={i.t("auctions.filter")}
        value={symbol}
        onChange={(ev) => setSymbol(ev.target.value)}
        options={[["", i.t("auctions.allSymbols")], ...(companies.data?.items ?? []).map((c) => [c.symbol, `${c.symbol} · ${c.name}`] as const)]}
      />
      <Load r={list}>
        {(d) => {
          const items = [...d.items, ...(moreFor?.items ?? [])];
          const hasMore = moreFor ? moreFor.cursor !== null : d.nextCursor !== null;
          if (items.length === 0) return <p className="muted">{i.t("auctions.none")}</p>;
          return (
            <>
              <div className="table-wrap">
                <table>
                  <thead>
                    <tr>
                      <th scope="col">{i.t("auctions.cleared")}</th>
                      <th scope="col">{i.t("auctions.kind")}</th>
                      <th scope="col">{i.t("auctions.results")}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {items.map((a) => {
                      const traded = a.results.filter((r) => r.price !== null && r.volume > 0);
                      return (
                        <tr key={a.id}>
                          <th scope="row">
                            <Link to={href("auction", { world: worldId, id: a.id })}>{i.dateTime(a.clearedAt)}</Link>
                          </th>
                          <td>{e("auctionKind", a.kind)}</td>
                          <td>
                            {traded.length === 0
                              ? i.t("auctions.nothingTraded", { count: a.results.length })
                              : traded
                                  .slice(0, 6)
                                  .map((r) => `${r.symbol} ${i.int(r.volume)} @ ${i.money(r.price!)}`)
                                  .join(" · ") + (traded.length > 6 ? ` · ${i.t("auctions.andMore", { count: traded.length - 6 })}` : "")}
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
              {hasMore ? <MoreButton onClick={() => void loadMore()} busy={moreFor?.busy ?? false} /> : null}
            </>
          );
        }}
      </Load>
    </Page>
  );
}

export function AuctionPage({ auctionId }: { auctionId: string }) {
  const i = useI18n();
  const e = useEnum();
  const { worldId } = useWorld();
  const auction = useResource(`/worlds/${worldId}/auctions/${auctionId}`, (signal) =>
    api.get("/worlds/{worldId}/auctions/{auctionId}", { path: { worldId, auctionId }, signal }),
  );
  const [chosen, setChosen] = useState<string | null>(null);
  return (
    <Page title={i.t("auction.title")}>
      <p>
        <Link to={href("auctions", { world: worldId })}>{i.t("auction.back")}</Link>
      </p>
      <Load r={auction}>
        {(a) => {
          const instruments = [...a.instruments].sort((x, y) => y.volume - x.volume || x.symbol.localeCompare(y.symbol));
          const inst = instruments.find((x) => x.symbol === chosen) ?? instruments[0];
          return (
            <>
              <p className="lead">
                {e("auctionKind", a.kind)} · {i.t("auction.scheduled", { time: i.dateTime(a.scheduledAt) })} ·{" "}
                {i.t("auction.clearedAt", { time: i.dateTime(a.clearedAt) })}
              </p>
              {instruments.length > 1 ? (
                <Select
                  label={i.t("auction.instrument")}
                  value={inst?.symbol ?? ""}
                  onChange={(ev) => setChosen(ev.target.value)}
                  options={instruments.map((x) => [x.symbol, `${x.symbol} · ${x.price === null ? i.t("auction.noPrice") : `${i.int(x.volume)} @ ${i.money(x.price)}`}`] as const)}
                />
              ) : null}
              {inst ? <InstrumentReplay worldId={worldId} inst={inst} /> : <p className="muted">{i.t("auction.noOrders")}</p>}
            </>
          );
        }}
      </Load>
    </Page>
  );
}

const STEPS = ["maxVolume", "minSurplus", "marketPressure", "referencePrice"] as const;

function InstrumentReplay({ worldId, inst }: { worldId: string; inst: AuctionInstrument }) {
  const i = useI18n();
  const range = maxVolumeRange(inst.curve);
  const atPrice = inst.curve.find((c) => c.price === inst.price);
  const surplus = atPrice ? atPrice.demand - atPrice.supply : null;
  const decided = inst.decidedBy ? STEPS.indexOf(inst.decidedBy as (typeof STEPS)[number]) : -1;
  return (
    <>
      <h2>
        <Link to={href("company", { world: worldId, symbol: inst.symbol })}>{inst.symbol}</Link>
      </h2>
      <dl className="facts">
        <div>
          <dt>{i.t("auction.price")}</dt>
          <dd>{inst.price === null ? i.t("auction.noPrice") : i.money(inst.price)}</dd>
        </div>
        <div>
          <dt>{i.t("auction.volume")}</dt>
          <dd>{i.int(inst.volume)}</dd>
        </div>
        <div>
          <dt>{i.t("company.refPrice")}</dt>
          <dd>{i.money(inst.refPrice)}</dd>
        </div>
        <div>
          <dt>{i.t("auction.band")}</dt>
          <dd>
            {inst.bandLow === null || inst.bandHigh === null ? i.t("auction.noBand") : `${i.money(inst.bandLow)} – ${i.money(inst.bandHigh)}`}
          </dd>
        </div>
        <div>
          <dt>{i.t("auction.maxVolumeRange")}</dt>
          <dd>{range ? `${i.money(range.low)} – ${i.money(range.high)}` : "–"}</dd>
        </div>
        <div>
          <dt>{i.t("auction.surplus")}</dt>
          <dd>{surplus === null ? "–" : `${surplus > 0 ? "+" : ""}${i.int(surplus)}`}</dd>
        </div>
      </dl>
      <AuctionCurves instrument={inst} />
      <Section title={i.t("auction.steps")}>
        <ol className="steps">
          {STEPS.map((s, k) => (
            <li key={s} className={k === decided ? "decided" : k > decided && decided >= 0 ? "skipped" : undefined}>
              <strong>{i.t(`auction.step.${s}`)}</strong>: {i.t(`auction.stepText.${s}`)}
              {k === decided ? <strong> {i.t("auction.decidedHere")}</strong> : null}
            </li>
          ))}
        </ol>
        {inst.decidedBy === null ? <p>{i.t("auction.nothingExecuted")}</p> : null}
      </Section>
      <Section title={i.t("auction.allocation")}>
        <p className="muted">{i.t("auction.allocationNote")}</p>
        <div className="grid-2">
          <Levels title={i.t("auction.buyLevels")} levels={inst.buyLevels} />
          <Levels title={i.t("auction.sellLevels")} levels={inst.sellLevels} />
        </div>
      </Section>
    </>
  );
}

function Levels({ title, levels }: { title: string; levels: readonly AuctionLevel[] }) {
  const i = useI18n();
  return (
    <div className="table-wrap">
      <table className="compact">
        <caption>{title}</caption>
        <thead>
          <tr>
            <th scope="col" className="num">{i.t("book.price")}</th>
            <th scope="col" className="num">{i.t("book.quantity")}</th>
            <th scope="col" className="num">{i.t("book.orders")}</th>
            <th scope="col" className="num">{i.t("auction.allocated")}</th>
            <th scope="col" className="num">{i.t("auction.fillRate")}</th>
          </tr>
        </thead>
        <tbody>
          {levels.length === 0 ? (
            <tr>
              <td colSpan={5} className="muted">
                {i.t("book.none")}
              </td>
            </tr>
          ) : (
            levels.map((l) => (
              <tr key={l.price} className={l.allocated > 0 && l.allocated < l.quantity ? "highlight" : undefined}>
                <td className="num">{i.money(l.price)}</td>
                <td className="num">{i.int(l.quantity)}</td>
                <td className="num">{i.int(l.orders)}</td>
                <td className="num">{i.int(l.allocated)}</td>
                <td className="num">
                  {l.quantity > 0 ? i.bps(Math.floor((l.allocated * 10_000) / l.quantity)) : "–"}
                  {l.allocated > 0 && l.allocated < l.quantity ? ` (${i.t("auction.marginal")})` : ""}
                </td>
              </tr>
            ))
          )}
        </tbody>
      </table>
    </div>
  );
}
