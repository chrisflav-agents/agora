// The frame of every chart (docs/design.md §8.6): a figure with a caption, a text summary as the
// chart's alternative, and a button that shows the data as a table.

import { useId, useState, type ReactNode } from "react";
import { useI18n } from "../i18n";

export function ChartFrame({
  title,
  summary,
  table,
  legend,
  children,
}: {
  title: string;
  /** A sentence that says what the chart shows (read instead of the picture). */
  summary: string;
  /** The data as a table, shown on demand. */
  table: ReactNode;
  legend?: ReactNode;
  children: ReactNode;
}) {
  const { t } = useI18n();
  const [showTable, setShowTable] = useState(false);
  const tableId = useId();
  return (
    <figure className="chart">
      <figcaption>
        <span className="chart-title">{title}</span>
        <button type="button" className="link" aria-expanded={showTable} aria-controls={tableId} onClick={() => setShowTable((v) => !v)}>
          {showTable ? t("chart.hideTable") : t("chart.showTable")}
        </button>
      </figcaption>
      <p className="sr-only">{summary}</p>
      {legend ? <div className="legend">{legend}</div> : null}
      <div className="chart-body" aria-hidden={showTable ? true : undefined}>
        {children}
      </div>
      <div id={tableId} hidden={!showTable} className="table-wrap">
        {showTable ? table : null}
      </div>
    </figure>
  );
}

/** A legend entry: a swatch with the series' line style and its name in text colour. */
export function LegendItem({ className, label, dashed }: { className: string; label: string; dashed?: boolean }) {
  return (
    <span className="legend-item">
      <svg width="18" height="10" aria-hidden="true">
        <line x1="0" y1="5" x2="18" y2="5" className={className} strokeDasharray={dashed ? "4 3" : undefined} />
      </svg>
      {label}
    </span>
  );
}
