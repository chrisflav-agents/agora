import { describe, expect, it } from "vitest";
import { extent, linearScale, linePath, niceDomain, niceStep, niceTicks, stepPath, timeTicks } from "./scale";

describe("linearScale", () => {
  it("maps and inverts, also with an inverted range (SVG y axis)", () => {
    const y = linearScale([100, 200], [300, 0]);
    expect(y(100)).toBe(300);
    expect(y(200)).toBe(0);
    expect(y(150)).toBe(150);
    expect(y.invert(75)).toBe(175);
  });
  it("maps a degenerate domain to the middle", () => {
    expect(linearScale([5, 5], [0, 100])(5)).toBe(50);
  });
});

describe("extent", () => {
  it("finds bounds or null", () => {
    expect(extent([3, 1, 2])).toEqual([1, 3]);
    expect(extent([])).toBeNull();
  });
});

describe("niceStep and niceTicks", () => {
  it("chooses 1-2-5 steps", () => {
    expect(niceStep(100, 5)).toBe(20);
    expect(niceStep(1000, 4)).toBe(200);
    expect(niceStep(0.9, 3)).toBe(0.2);
  });
  it("covers the range with round values", () => {
    expect(niceTicks(97, 203, 5)).toEqual([100, 120, 140, 160, 180, 200]);
    expect(niceTicks(0, 3, 10)).toEqual([0, 1, 2, 3]);
    expect(niceTicks(0, 1, 4, false)).toEqual([0, 0.2, 0.4, 0.6, 0.8, 1]);
    expect(niceTicks(7, 7)).toEqual([7]);
  });
  it("extends domains to steps and pads flat data", () => {
    expect(niceDomain(97, 203)).toEqual([80, 220]);
    expect(niceDomain(1000, 1000)).toEqual([950, 1050]);
  });
});

describe("timeTicks", () => {
  it("uses round minutes, hours and days", () => {
    const t0 = Date.UTC(2027, 0, 4, 10, 3);
    expect(timeTicks(t0, t0 + 50 * 60_000, 5).map((t) => new Date(t).toISOString().slice(11, 16))).toEqual([
      "10:15",
      "10:30",
      "10:45",
    ]);
    const d0 = Date.UTC(2027, 0, 1, 5);
    const days = timeTicks(d0, d0 + 5 * 86_400_000, 5);
    expect(days.every((t) => t % 86_400_000 === 0)).toBe(true);
    expect(days).toHaveLength(5);
  });
});

describe("paths", () => {
  it("draws steps and lines", () => {
    expect(stepPath([[0, 10], [5, 20], [9, 0]])).toBe("M0,10H5V20H9V0");
    expect(linePath([[0, 1.04], [2.25, 3]])).toBe("M0,1L2.3,3");
    expect(stepPath([])).toBe("");
  });
});
