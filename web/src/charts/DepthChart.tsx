// Depth chart of an order book (design §8.1): cumulative quantity bid at or above each price
// (left) and offered at or below it (right), as step areas, with the indicative auction price.

import type { BookLevel } from "../api/types";
import { useI18n } from "../i18n";
import { ChartFrame, LegendItem } from "./ChartFrame";
import { linearScale, niceDomain, niceTicks, stepPath } from "./scale";

const W = 640;
const H = 200;
const M = { top: 10, right: 56, bottom: 22, left: 36 };

/** Cumulative quantities from the best level outwards: `[price, total]` pairs. */
export function cumulate(levels: readonly BookLevel[]): [number, number][] {
  let total = 0;
  return levels.map((l) => [l.price, (total += l.quantity)]);
}

export function DepthChart({
  bids,
  asks,
  indicativePrice,
}: {
  bids: readonly BookLevel[];
  asks: readonly BookLevel[];
  indicativePrice?: number | undefined;
}) {
  const i = useI18n();
  const title = i.t("chart.depth");
  const b = cumulate(bids);
  const a = cumulate(asks);
  if (b.length === 0 && a.length === 0) {
    return (
      <ChartFrame title={title} summary={i.t("book.empty")} table={null}>
        <p className="muted">{i.t("book.empty")}</p>
      </ChartFrame>
    );
  }
  const prices = [...b, ...a].map((p) => p[0]);
  const [p0, p1] = niceDomain(Math.min(...prices), Math.max(...prices));
  const maxQ = Math.max(1, ...[...b, ...a].map((p) => p[1]));
  const x = linearScale([p0, p1], [M.left, W - M.right]);
  const y = linearScale([0, maxQ], [H - M.bottom, M.top]);
  // bids: from the best price leftwards; asks: from the best price rightwards
  const bidPts: [number, number][] = b.map(([p, q]) => [x(p), y(q)]);
  const askPts: [number, number][] = a.map(([p, q]) => [x(p), y(q)]);
  const area = (pts: [number, number][], edge: number) =>
    pts.length === 0 ? "" : `${stepPath([[pts[0]![0], y(0)], ...pts, [edge, pts[pts.length - 1]![1]]])}V${y(0)}Z`;
  return (
    <ChartFrame
      title={title}
      summary={i.t("chart.depthSummary", {
        bidQty: i.int(b[b.length - 1]?.[1] ?? 0),
        askQty: i.int(a[a.length - 1]?.[1] ?? 0),
        bestBid: bids[0] ? i.money(bids[0].price) : "–",
        bestAsk: asks[0] ? i.money(asks[0].price) : "–",
      })}
      legend={
        <>
          <LegendItem className="series-1" label={i.t("book.bids")} />
          <LegendItem className="series-2" label={i.t("book.asks")} dashed />
        </>
      }
      table={
        <table>
          <caption className="sr-only">{title}</caption>
          <thead>
            <tr>
              <th scope="col">{i.t("book.side")}</th>
              <th scope="col">{i.t("book.price")}</th>
              <th scope="col">{i.t("chart.cumulative")}</th>
            </tr>
          </thead>
          <tbody>
            {b.map(([p, q]) => (
              <tr key={`b${p}`}>
                <td>{i.t("book.bid")}</td>
                <td className="num">{i.money(p)}</td>
                <td className="num">{i.int(q)}</td>
              </tr>
            ))}
            {a.map(([p, q]) => (
              <tr key={`a${p}`}>
                <td>{i.t("book.ask")}</td>
                <td className="num">{i.money(p)}</td>
                <td className="num">{i.int(q)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      }
    >
      <svg viewBox={`0 0 ${W} ${H}`} className="plot" role="img" aria-label={title}>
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
        <path d={area(bidPts, M.left)} className="area series-1" />
        <path d={area(askPts, W - M.right)} className="area series-2" strokeDasharray="6 3" />
        {indicativePrice ? (
          <line className="ref-mark" x1={x(indicativePrice)} x2={x(indicativePrice)} y1={M.top} y2={H - M.bottom} strokeDasharray="4 3" />
        ) : null}
      </svg>
    </ChartFrame>
  );
}
