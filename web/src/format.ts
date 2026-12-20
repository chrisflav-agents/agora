// Amounts arrive from the API as integers: money in cents, shares in units, rates in basis points
// (docs/design.md §3.1). The UI formats them without ever going through floating point, so what
// is shown is exactly what the engine holds. Dates and numbers follow the chosen language.

/** Formats an amount in cents, e.g. `formatCents(123405, "en") === "1,234.05"`. */
export function formatCents(cents: number | bigint, locale: string): string {
  const value = BigInt(cents);
  const negative = value < 0n;
  const abs = negative ? -value : value;
  const whole = new Intl.NumberFormat(locale).format(abs / 100n);
  const frac = (abs % 100n).toString().padStart(2, "0");
  return `${negative ? "-" : ""}${whole}${decimalSeparator(locale)}${frac}`;
}

function decimalSeparator(locale: string): string {
  return new Intl.NumberFormat(locale).formatToParts(1.5).find((p) => p.type === "decimal")?.value ?? ".";
}

/** Money in the game's currency A$ (design §8.5): `A$1,234.05` in English, `1.234,05 A$` in German. */
export function formatMoney(cents: number | bigint, locale: string): string {
  const s = formatCents(cents, locale);
  return locale.startsWith("de") ? `${s}\u00a0A$` : s.startsWith("-") ? `-A$${s.slice(1)}` : `A$${s}`;
}

/** A whole number (shares, counts) with grouping. */
export function formatInt(n: number | bigint, locale: string): string {
  return new Intl.NumberFormat(locale).format(n);
}

/**
 * Basis points as a percentage with two decimals, exactly: `formatBps(1234, "en") === "12.34 %"`.
 * With `signed`, positive values get a `+`.
 */
export function formatBps(bps: number, locale: string, signed = false): string {
  const v = Math.trunc(bps);
  const sign = v < 0 ? "-" : signed && v > 0 ? "+" : "";
  const abs = Math.abs(v);
  const whole = new Intl.NumberFormat(locale).format(Math.floor(abs / 100));
  return `${sign}${whole}${decimalSeparator(locale)}${String(abs % 100).padStart(2, "0")}\u00a0%`;
}

/** A score (design §3.5: bps, 10 000 = break-even) as the return it stands for, e.g. `+5.23 %`. */
export function formatScore(score: number, locale: string): string {
  return formatBps(score - 10_000, locale, true);
}

/** `numerator / denominator` with two decimals, rounded half up, in integers (e.g. the P/B ratio). */
export function formatRatio(numerator: number, denominator: number, locale: string): string {
  if (denominator <= 0) return "–";
  const hundredths = Math.floor((numerator * 200 + denominator) / (2 * denominator));
  return `${formatInt(Math.floor(hundredths / 100), locale)}${decimalSeparator(locale)}${String(hundredths % 100).padStart(2, "0")}`;
}

/** Direction of a change, for an arrow that does not rely on colour alone (design §8.6). */
export function direction(change: number | null | undefined): "up" | "down" | "flat" {
  if (change === null || change === undefined || change === 0) return "flat";
  return change > 0 ? "up" : "down";
}

export function arrow(change: number | null | undefined): string {
  return { up: "▲", down: "▼", flat: "■" }[direction(change)];
}

/** A timestamp of the API (RFC 3339, UTC) as local date and time. */
export function formatDateTime(iso: string | null | undefined, locale: string): string {
  if (!iso) return "–";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return iso;
  return new Intl.DateTimeFormat(locale, { dateStyle: "medium", timeStyle: "medium" }).format(d);
}

export function formatTime(iso: string | null | undefined, locale: string): string {
  if (!iso) return "–";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return iso;
  return new Intl.DateTimeFormat(locale, { timeStyle: "medium" }).format(d);
}

/** A duration as `h:mm:ss` or `m:ss` (countdowns); negative durations count as zero. */
export function formatDuration(ms: number): string {
  const total = Math.max(0, Math.ceil(ms / 1000));
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  const s = total % 60;
  const ss = String(s).padStart(2, "0");
  if (h > 0) return `${h}:${String(m).padStart(2, "0")}:${ss}`;
  return `${m}:${ss}`;
}

/** A duration in seconds in words, using the largest fitting unit (`90` → `1.5 min`). */
export function formatSeconds(seconds: number, locale: string): string {
  const units: [number, Intl.NumberFormatOptions["unit"]][] = [
    [86_400, "day"],
    [3600, "hour"],
    [60, "minute"],
    [1, "second"],
  ];
  for (const [size, unit] of units) {
    if (seconds >= size || size === 1) {
      return new Intl.NumberFormat(locale, { style: "unit", unit, unitDisplay: "short", maximumFractionDigits: 1 }).format(
        seconds / size,
      );
    }
  }
  return String(seconds);
}
