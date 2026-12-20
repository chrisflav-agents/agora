// Supply and demand of one call auction (design §4.4, §8.2 replay): demand D(p) and supply Σ(p)
// at every breakpoint as step curves over the price, the range of maximum executable volume
// shaded, the price band dashed and the chosen price marked.

import type { AuctionInstrument } from "../api/types";
import { useI18n } from "../i18n";
import { ChartFrame, LegendItem } from "./ChartFrame";
import { linearScale, niceDomain, niceTicks, stepPath } from "./scale";

const W = 640;
const H = 260;
const M = { top: 12, right: 64, bottom: 24, left: 36 };

/** The prices of the curve at which the executable volume `min(D, Σ)` is largest. */
export function maxVolumeRange(curve: AuctionInstrument["curve"]): { low: number; high: number; volume: number } | null {
  let best = 0;
  for (const c of curve) best = Math.max(best, Math.min(c.demand, c.supply));
  if (best === 0) return null;
  const at = curve.filter((c) => Math.min(c.demand, c.supply) === best).map((c) => c.price);
  return { low: Math.min(...at), high: Math.max(...at), volume: best };
}

export function AuctionCurves({ instrument }: { instrument: AuctionInstrument }) {
  const i = useI18n();
  const title = i.t("auction.curves", { symbol: instrument.symbol });
  const curve = [...instrument.curve].sort((a, b) => a.price - b.price);
  if (curve.length === 0) {
    return (
      <ChartFrame title={title} summary={i.t("auction.noOrders")} table={null}>
        <p className="muted">{i.t("auction.noOrders")}</p>
      </ChartFrame>
    );
  }
  const prices = curve.map((c) => c.price);
  const [p0, p1] = niceDomain(Math.min(...prices), Math.max(...prices));
  const maxQ = Math.max(1, ...curve.flatMap((c) => [c.demand, c.supply]));
  const x = linearScale([p0, p1], [M.left, W - M.right]);
  const y = linearScale([0, maxQ], [H - M.bottom, M.top]);
  const range = maxVolumeRange(curve);
  const demand = stepPath(curve.map((c) => [x(c.price), y(c.demand)]));
  const supply = stepPath(curve.map((c) => [x(c.price), y(c.supply)]));
  const vline = (p: number | null, cls: string, dash?: string) =>
    p === null ? null : <line className={cls} x1={x(p)} x2={x(p)} y1={M.top} y2={H - M.bottom} strokeDasharray={dash} />;

  return (
    <ChartFrame
      title={title}
      summary={i.t("auction.curvesSummary", {
        price: instrument.price === null ? i.t("auction.noPrice") : i.money(instrument.price),
        volume: i.int(instrument.volume),
        low: range ? i.money(range.low) : "–",
        high: range ? i.money(range.high) : "–",
      })}
      legend={
        <>
          <LegendItem className="series-1" label={i.t("auction.demand")} />
          <LegendItem className="series-2" label={i.t("auction.supply")} dashed />
        </>
      }
      table={
        <table>
          <caption className="sr-only">{title}</caption>
          <thead>
            <tr>
              <th scope="col">{i.t("book.price")}</th>
              <th scope="col">{i.t("auction.demand")}</th>
              <th scope="col">{i.t("auction.supply")}</th>
              <th scope="col">{i.t("auction.executable")}</th>
            </tr>
          </thead>
          <tbody>
            {curve.map((c) => (
              <tr key={c.price} className={c.price === instrument.price ? "highlight" : undefined}>
                <th scope="row" className="num">
                  {i.money(c.price)}
                  {c.price === instrument.price ? ` (${i.t("auction.chosen")})` : ""}
                </th>
                <td className="num">{i.int(c.demand)}</td>
                <td className="num">{i.int(c.supply)}</td>
                <td className="num">{i.int(Math.min(c.demand, c.supply))}</td>
              </tr>
            ))}
          </tbody>
        </table>
      }
    >
      <svg viewBox={`0 0 ${W} ${H}`} className="plot" role="img" aria-label={title}>
        {range ? (
          <rect className="range" x={x(range.low) - 2} width={x(range.high) - x(range.low) + 4} y={M.top} height={H - M.bottom - M.top} />
        ) : null}
        {niceTicks(0, maxQ, 4).map((v) => (
          <g key={v} className="grid">
            <line x1={M.left} x2={W - M.right} y1={y(v)} y2={y(v)} />
            <text x={W - M.right + 6} y={y(v) + 4} className="tick">
              {i.int(v)}
            </text>
          </g>
        ))}
        {niceTicks(p0, p1, 5).map((p) => (
          <text key={p} x={x(p)} y={H - 6} textAnchor="middle" className="tick">
            {i.money(p)}
          </text>
        ))}
        {vline(instrument.bandLow, "ref-band", "2 3")}
        {vline(instrument.bandHigh, "ref-band", "2 3")}
        <path d={demand} className="line series-1" />
        <path d={supply} className="line series-2" strokeDasharray="6 3" />
        {vline(instrument.price, "ref-mark")}
      </svg>
    </ChartFrame>
  );
}
