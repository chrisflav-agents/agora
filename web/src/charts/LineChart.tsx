// A multi-series line chart over time (score history, design §8.2). Series take the categorical
// slots in a fixed order and differ by dash pattern as well, and the legend names them, so no
// series is told apart by colour alone.

import { useState, type KeyboardEvent, type PointerEvent } from "react";
import { useI18n } from "../i18n";
import { ChartFrame, LegendItem } from "./ChartFrame";
import { extent, linearScale, linePath, niceDomain, niceTicks, timeTicks } from "./scale";

export interface Series {
  name: string;
  points: readonly (readonly [number, number])[];
}

const W = 640;
const H = 260;
const M = { top: 12, right: 72, bottom: 24, left: 40 };
const DASHES = [undefined, "6 3", "2 3", "8 3 2 3"];
/** At most this many series (fixed slot order; more would need colours that cannot be told apart). */
export const MAX_SERIES = 8;

export function LineChart({
  title,
  series,
  format,
}: {
  title: string;
  series: readonly Series[];
  format: (v: number) => string;
}) {
  const i = useI18n();
  const shown = series.slice(0, MAX_SERIES).filter((s) => s.points.length > 0);
  const times = [...new Set(shown.flatMap((s) => s.points.map((p) => p[0])))].sort((a, b) => a - b);
  const [sel, setSel] = useState<number | null>(null);
  if (shown.length === 0 || times.length === 0) {
    return (
      <ChartFrame title={title} summary={i.t("chart.noData")} table={null}>
        <p className="muted">{i.t("chart.noData")}</p>
      </ChartFrame>
    );
  }
  const t0 = times[0]!;
  const t1 = times[times.length - 1]!;
  const [lo, hi] = extent(shown.flatMap((s) => s.points.map((p) => p[1])))!;
  const [d0, d1] = niceDomain(lo, hi);
  const x = linearScale([t0, t1], [M.left, W - M.right]);
  const y = linearScale([d0, d1], [H - M.bottom, M.top]);
  const selT = sel === null ? null : times[sel]!;
  const valueAt = (s: Series, t: number) => s.points.find((p) => p[0] === t)?.[1];

  const onKey = (e: KeyboardEvent) => {
    const cur = sel ?? times.length - 1;
    if (e.key === "ArrowLeft") setSel(Math.max(0, cur - 1));
    else if (e.key === "ArrowRight") setSel(Math.min(times.length - 1, cur + 1));
    else return;
    e.preventDefault();
  };
  const onMove = (e: PointerEvent<SVGSVGElement>) => {
    const box = e.currentTarget.getBoundingClientRect();
    const t = x.invert(((e.clientX - box.left) / box.width) * W);
    let best = 0;
    for (let k = 1; k < times.length; k++) if (Math.abs(times[k]! - t) < Math.abs(times[best]! - t)) best = k;
    setSel(best);
  };

  return (
    <ChartFrame
      title={title}
      summary={i.t("chart.lineSummary", {
        series: shown.map((s) => `${s.name} ${format(s.points[s.points.length - 1]![1])}`).join(", "),
        from: i.dateTime(new Date(t0).toISOString()),
        to: i.dateTime(new Date(t1).toISOString()),
      })}
      legend={shown.map((s, k) => (
        <LegendItem key={s.name} className={`series-${k + 1}`} label={s.name} dashed={k % DASHES.length !== 0} />
      ))}
      table={
        <table>
          <caption className="sr-only">{title}</caption>
          <thead>
            <tr>
              <th scope="col">{i.t("chart.time")}</th>
              {shown.map((s) => (
                <th key={s.name} scope="col">
                  {s.name}
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {times.map((t) => (
              <tr key={t}>
                <th scope="row">{i.dateTime(new Date(t).toISOString())}</th>
                {shown.map((s) => {
                  const v = valueAt(s, t);
                  return (
                    <td key={s.name} className="num">
                      {v === undefined ? "–" : format(v)}
                    </td>
                  );
                })}
              </tr>
            ))}
          </tbody>
        </table>
      }
    >
      {selT !== null ? (
        <p className="chart-readout">
          {i.dateTime(new Date(selT).toISOString())}:{" "}
          {shown
            .map((s) => [s.name, valueAt(s, selT)] as const)
            .filter(([, v]) => v !== undefined)
            .map(([n, v]) => `${n} ${format(v!)}`)
            .join(" · ")}
        </p>
      ) : (
        <p className="chart-readout muted">{i.t("chart.hoverHint")}</p>
      )}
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
              {format(v)}
            </text>
          </g>
        ))}
        {timeTicks(t0, t1, 5).map((t) => (
          <text key={t} x={x(t)} y={H - 6} textAnchor="middle" className="tick">
            {t1 - t0 < 2 * 86_400_000
              ? new Date(t).toLocaleString(i.lang, { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" })
              : new Date(t).toLocaleDateString(i.lang, { month: "short", day: "numeric" })}
          </text>
        ))}
        {shown.map((s, k) => (
          <path
            key={s.name}
            d={linePath(s.points.map(([t, v]) => [x(t), y(v)]))}
            className={`line series-${k + 1}`}
            strokeDasharray={DASHES[k % DASHES.length]}
          />
        ))}
        {selT !== null ? <line className="crosshair" x1={x(selT)} x2={x(selT)} y1={M.top} y2={H - M.bottom} /> : null}
      </svg>
    </ChartFrame>
  );
}
