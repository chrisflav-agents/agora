import { describe, expect, it } from "vitest";
import { formatCents } from "./format";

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
