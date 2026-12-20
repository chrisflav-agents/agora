// A sparkline for table rows (design §8.2): the trend of recent closes. It is decorative next to
// the change column, which carries the same information as text.

import { extent, linearScale, linePath } from "./scale";

export function Sparkline({ values, width = 80, height = 22 }: { values: readonly number[]; width?: number; height?: number }) {
  if (values.length < 2) return null;
  const [lo, hi] = extent(values)!;
  const x = linearScale([0, values.length - 1], [1, width - 1]);
  const y = linearScale([lo, hi], [height - 2, 2]);
  const first = values[0]!;
  const last = values[values.length - 1]!;
  const dir = last > first ? "up" : last < first ? "down" : "flat";
  return (
    <svg width={width} height={height} className={`sparkline ${dir}`} aria-hidden="true" focusable="false">
      <path d={linePath(values.map((v, k) => [x(k), y(v)]))} />
    </svg>
  );
}
