import { describe, expect, it } from "vitest";
import {
  arrow,
  formatBps,
  formatCents,
  formatDuration,
  formatInt,
  formatMoney,
  formatRatio,
  formatScore,
  formatSeconds,
} from "./format";

describe("formatCents", () => {
  it("formats with English separators", () => {
    expect(formatCents(123405, "en")).toBe("1,234.05");
  });
  it("formats with German separators", () => {
    expect(formatCents(123405, "de")).toBe("1.234,05");
  });
  it("keeps the sign and pads the fraction", () => {
    expect(formatCents(-7, "en")).toBe("-0.07");
  });
  it("is exact beyond the float range", () => {
    expect(formatCents(2n ** 60n, "en")).toBe("11,529,215,046,068,469.76");
  });
});

describe("formatMoney", () => {
  it("puts the currency where each language expects it", () => {
    expect(formatMoney(123405, "en")).toBe("A$1,234.05");
    expect(formatMoney(-5, "en")).toBe("-A$0.05");
    expect(formatMoney(123405, "de")).toBe("1.234,05\u00a0A$");
  });
});

describe("formatBps and formatScore", () => {
  it("shows two exact decimals", () => {
    expect(formatBps(1234, "en")).toBe("12.34\u00a0%");
    expect(formatBps(5, "de")).toBe("0,05\u00a0%");
    expect(formatBps(-250, "en", true)).toBe("-2.50\u00a0%");
    expect(formatBps(250, "en", true)).toBe("+2.50\u00a0%");
    expect(formatBps(0, "en", true)).toBe("0.00\u00a0%");
  });
  it("shows a score as the return over break-even", () => {
    expect(formatScore(10_523, "en")).toBe("+5.23\u00a0%");
    expect(formatScore(9_000, "de")).toBe("-10,00\u00a0%");
  });
});

describe("formatRatio", () => {
  it("rounds half up in integers", () => {
    expect(formatRatio(150, 100, "en")).toBe("1.50");
    expect(formatRatio(1, 3, "en")).toBe("0.33");
    expect(formatRatio(2, 3, "de")).toBe("0,67");
    expect(formatRatio(1, 0, "en")).toBe("–");
  });
});

describe("other formats", () => {
  it("groups integers", () => {
    expect(formatInt(1234567, "de")).toBe("1.234.567");
  });
  it("formats countdowns", () => {
    expect(formatDuration(65_000)).toBe("1:05");
    expect(formatDuration(3_725_000)).toBe("1:02:05");
    expect(formatDuration(-5)).toBe("0:00");
    expect(formatDuration(1)).toBe("0:01");
  });
  it("names durations in the largest unit", () => {
    expect(formatSeconds(600, "en")).toBe("10 min");
    expect(formatSeconds(86_400, "en")).toBe("1 day");
  });
  it("marks direction with a symbol, not only colour", () => {
    expect(arrow(5)).toBe("▲");
    expect(arrow(-1)).toBe("▼");
    expect(arrow(null)).toBe("■");
  });
});
