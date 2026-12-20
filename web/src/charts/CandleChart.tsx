// Candlestick chart of a company's price (design §8.2), with the current mark price and BVPS as
// reference lines. Rising candles are hollow and falling ones filled, so direction never depends
// on colour alone. Hover or the arrow keys pick a candle; its values show above the chart.

import { useState, type KeyboardEvent } from "react";
import type { Candle } from "../api/types";
import { useI18n } from "../i18n";
import { ChartFrame, LegendItem } from "./ChartFrame";
import { extent, linearScale, niceDomain, niceTicks, timeTicks } from "./scale";

const W = 640;
const H = 280;
const M = { top: 12, right: 64, bottom: 24, left: 24 };
const VOL_H = 40;

export function CandleChart({
  candles,
  intervalMs,
  markPrice,
  bvpsCents,
}: {
  candles: readonly Candle[];
  intervalMs: number;
  markPrice?: number | undefined;
  bvpsCents?: number | undefined;
}) {
  const i = useI18n();
  const [sel, setSel] = useState<number | null>(null);
  const title = i.t("chart.price");
  if (candles.length === 0) {
    return (
      <ChartFrame title={title} summary={i.t("chart.noData")} table={null}>
        <p className="muted">{i.t("chart.noData")}</p>
      </ChartFrame>
    );
  }
  const times = candles.map((c) => Date.parse(c.start));
  const t0 = times[0]!;
  const t1 = times[times.length - 1]! + intervalMs;
  const refs = [markPrice, bvpsCents].filter((v): v is number => v !== undefined && v > 0);
  const [lo, hi] = extent([...candles.flatMap((c) => [c.low, c.high]), ...refs])!;
  const [d0, d1] = niceDomain(lo, hi);
  const x = linearScale([t0, t1], [M.left, W - M.right]);
  const y = linearScale([d0, d1], [H - M.bottom - VOL_H - 4, M.top]);
  const maxVol = Math.max(1, ...candles.map((c) => c.volume));
  const vy = linearScale([0, maxVol], [H - M.bottom, H - M.bottom - VOL_H]);
  // at most 16 px wide, so that a few candles do not turn into blocks
  const bw = Math.min(16, Math.max(1, ((W - M.left - M.right) / Math.max(candles.length, (t1 - t0) / intervalMs)) * 0.7));
  const first = candles[0]!;
  const last = candles[candles.length - 1]!;
  const shown = sel === null ? last : candles[sel]!;

  const onKey = (e: KeyboardEvent) => {
    const cur = sel ?? candles.length - 1;
    if (e.key === "ArrowLeft") setSel(Math.max(0, cur - 1));
    else if (e.key === "ArrowRight") setSel(Math.min(candles.length - 1, cur + 1));
    else if (e.key === "Home") setSel(0);
    else if (e.key === "End") setSel(candles.length - 1);
    else return;
    e.preventDefault();
  };
  const onMove = (e: React.PointerEvent<SVGSVGElement>) => {
    const box = e.currentTarget.getBoundingClientRect();
    const t = x.invert(((e.clientX - box.left) / box.width) * W);
    let best = 0;
    for (let k = 1; k < times.length; k++) if (Math.abs(times[k]! - t) < Math.abs(times[best]! - t)) best = k;
    setSel(best);
  };

  return (
    <ChartFrame
      title={title}
      summary={i.t("chart.candleSummary", {
        count: candles.length,
        from: i.dateTime(first.start),
        to: i.dateTime(last.start),
        open: i.money(first.open),
        close: i.money(last.close),
        low: i.money(lo),
        high: i.money(hi),
      })}
      legend={
        <>
          {markPrice ? <LegendItem className="ref-mark" label={i.t("company.markPrice")} dashed /> : null}
          {bvpsCents ? <LegendItem className="ref-bvps" label={i.t("company.bvps")} dashed /> : null}
        </>
      }
      table={
        <table>
          <caption className="sr-only">{title}</caption>
          <thead>
            <tr>
              <th scope="col">{i.t("chart.time")}</th>
              <th scope="col">{i.t("chart.open")}</th>
              <th scope="col">{i.t("chart.high")}</th>
              <th scope="col">{i.t("chart.low")}</th>
              <th scope="col">{i.t("chart.close")}</th>
              <th scope="col">{i.t("chart.volume")}</th>
            </tr>
          </thead>
          <tbody>
            {candles.map((c) => (
              <tr key={c.start}>
                <th scope="row">{i.dateTime(c.start)}</th>
                <td className="num">{i.money(c.open)}</td>
                <td className="num">{i.money(c.high)}</td>
                <td className="num">{i.money(c.low)}</td>
                <td className="num">{i.money(c.close)}</td>
                <td className="num">{i.int(c.volume)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      }
    >
      <p className="chart-readout" aria-live="off">
        {i.dateTime(shown.start)} · {i.t("chart.open")} {i.money(shown.open)} · {i.t("chart.high")} {i.money(shown.high)} ·{" "}
        {i.t("chart.low")} {i.money(shown.low)} · {i.t("chart.close")} {i.money(shown.close)} · {i.t("chart.volume")}{" "}
        {i.int(shown.volume)}
      </p>
      <svg
        viewBox={`0 0 ${W} ${H}`}
        className="plot"
        role="img"
        aria-label={title}
        tabIndex={0}
        onKeyDown={onKey}
        onPointerMove={onMove}
        onPointerLeave={() => setSel(null)}
      >
        {niceTicks(d0, d1, 5).map((v) => (
          <g key={v} className="grid">
            <line x1={M.left} x2={W - M.right} y1={y(v)} y2={y(v)} />
            <text x={W - M.right + 6} y={y(v) + 4} className="tick">
              {i.money(v)}
            </text>
          </g>
        ))}
        {timeTicks(t0, t1, 5).map((t) => (
          <text key={t} x={x(t)} y={H - 6} textAnchor="middle" className="tick">
            {intervalMs >= 86_400_000 ? new Date(t).toLocaleDateString(i.lang) : new Date(t).toLocaleTimeString(i.lang, { hour: "2-digit", minute: "2-digit" })}
          </text>
        ))}
        {candles.map((c, k) => {
          const cx = x(times[k]! + intervalMs / 2);
          const up = c.close >= c.open;
          const top = y(Math.max(c.open, c.close));
          const bottom = y(Math.min(c.open, c.close));
          return (
            <g key={c.start} className={up ? "candle up" : "candle down"} opacity={sel === null || sel === k ? 1 : 0.55}>
              <line x1={cx} x2={cx} y1={y(c.high)} y2={y(c.low)} />
              <rect x={cx - bw / 2} y={top} width={bw} height={Math.max(1, bottom - top)} />
              <rect className="vol" x={cx - bw / 2} y={vy(c.volume)} width={bw} height={H - M.bottom - vy(c.volume)} />
            </g>
          );
        })}
        {markPrice ? <line className="ref-mark" x1={M.left} x2={W - M.right} y1={y(markPrice)} y2={y(markPrice)} strokeDasharray="4 3" /> : null}
        {bvpsCents ? <line className="ref-bvps" x1={M.left} x2={W - M.right} y1={y(bvpsCents)} y2={y(bvpsCents)} strokeDasharray="4 3" /> : null}
      </svg>
    </ChartFrame>
  );
}
