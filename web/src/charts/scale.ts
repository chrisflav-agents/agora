// Scales and ticks for the SVG charts (docs/design.md §8.1: charts written for agora, no chart
// library). Values are integers from the API (cents, shares, ms); scales map them to pixels.

export interface LinearScale {
  (v: number): number;
  domain: readonly [number, number];
  range: readonly [number, number];
  invert(px: number): number;
}

/** A linear map from `domain` to `range`; a degenerate domain maps to the middle of the range. */
export function linearScale(domain: readonly [number, number], range: readonly [number, number]): LinearScale {
  const [d0, d1] = domain;
  const [r0, r1] = range;
  const span = d1 - d0;
  const f = ((v: number) => (span === 0 ? (r0 + r1) / 2 : r0 + ((v - d0) / span) * (r1 - r0))) as LinearScale;
  f.domain = domain;
  f.range = range;
  f.invert = (px: number) => (r1 === r0 ? d0 : d0 + ((px - r0) / (r1 - r0)) * span);
  return f;
}

/** The smallest and largest of the values, or `null` for none. */
export function extent(values: Iterable<number>): [number, number] | null {
  let lo = Infinity;
  let hi = -Infinity;
  for (const v of values) {
    if (v < lo) lo = v;
    if (v > hi) hi = v;
  }
  return lo === Infinity ? null : [lo, hi];
}

/** A step of 1, 2 or 5 times a power of ten close to `span / count`. */
export function niceStep(span: number, count: number): number {
  if (span <= 0 || count <= 0) return 1;
  const raw = span / count;
  const power = 10 ** Math.floor(Math.log10(raw));
  const f = raw / power;
  const m = f < 1.5 ? 1 : f < 3 ? 2 : f < 7 ? 5 : 10;
  return m * power;
}

/**
 * About `count` round tick values covering [lo, hi]. With `integer`, steps are at least 1 (cents
 * and shares cannot be split).
 */
export function niceTicks(lo: number, hi: number, count = 5, integer = true): number[] {
  if (lo === hi) return [lo];
  if (lo > hi) [lo, hi] = [hi, lo];
  let step = niceStep(hi - lo, count);
  if (integer) step = Math.max(1, Math.round(step));
  const first = Math.ceil(lo / step) * step;
  const out: number[] = [];
  for (let v = first; v <= hi + step * 1e-9; v += step) out.push(Number(v.toPrecision(12)));
  return out;
}

/** Extends [lo, hi] to the enclosing multiples of a nice step, with a margin for flat data. */
export function niceDomain(lo: number, hi: number, count = 5): [number, number] {
  if (lo === hi) {
    const pad = Math.max(1, Math.abs(lo) * 0.05);
    return [lo - pad, hi + pad];
  }
  const step = niceStep(hi - lo, count);
  return [Math.floor(lo / step) * step, Math.ceil(hi / step) * step];
}

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;
const TIME_STEPS = [MINUTE, 5 * MINUTE, 15 * MINUTE, 30 * MINUTE, HOUR, 3 * HOUR, 6 * HOUR, 12 * HOUR, DAY, 2 * DAY, 7 * DAY, 30 * DAY];

/** Tick times (ms) on round UTC minutes, hours or days, about `count` of them over [t0, t1]. */
export function timeTicks(t0: number, t1: number, count = 5): number[] {
  if (t1 <= t0) return [t0];
  const want = (t1 - t0) / count;
  const step = TIME_STEPS.find((s) => s >= want) ?? TIME_STEPS[TIME_STEPS.length - 1]!;
  const out: number[] = [];
  for (let t = Math.ceil(t0 / step) * step; t <= t1; t += step) out.push(t);
  return out;
}

/** The step function through `points` as an SVG path (`x` sorted), each value held until the next x. */
export function stepPath(points: readonly (readonly [number, number])[]): string {
  if (points.length === 0) return "";
  let d = `M${fmt(points[0]![0])},${fmt(points[0]![1])}`;
  for (let i = 1; i < points.length; i++) {
    const [x, y] = points[i]!;
    d += `H${fmt(x)}V${fmt(y)}`;
  }
  return d;
}

/** A polyline through `points` as an SVG path. */
export function linePath(points: readonly (readonly [number, number])[]): string {
  return points.map(([x, y], i) => `${i === 0 ? "M" : "L"}${fmt(x)},${fmt(y)}`).join("");
}

function fmt(v: number): string {
  return String(Math.round(v * 10) / 10);
}
