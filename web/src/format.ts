// Amounts arrive from the API as integers: money in cents, shares in units
// (docs/design.md §3.1). The UI formats them without ever going through
// floating point, so what is shown is exactly what the engine holds.

/** Formats an amount in cents, e.g. `formatCents(123405, "en") === "1,234.05"`. */
export function formatCents(cents: number | bigint, locale: string): string {
  const value = BigInt(cents);
  const negative = value < 0n;
  const abs = negative ? -value : value;
  const whole = new Intl.NumberFormat(locale).format(abs / 100n);
  const frac = (abs % 100n).toString().padStart(2, "0");
  const decimal = new Intl.NumberFormat(locale).formatToParts(1.5).find((p) => p.type === "decimal")?.value ?? ".";
  return `${negative ? "-" : ""}${whole}${decimal}${frac}`;
}
