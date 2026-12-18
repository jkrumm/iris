import { describe, expect, test } from "bun:test";
import { dashFor, fitLabel, spreadLabels } from "./directLabels";

describe("dashFor", () => {
  test("the first five series have five different patterns", () => {
    const patterns = [0, 1, 2, 3, 4].map((i) => dashFor(i).join(","));
    expect(new Set(patterns).size).toBe(5);
  });

  test("a sixth series repeats the first pattern", () => {
    expect(dashFor(5)).toEqual(dashFor(0));
  });
});

describe("spreadLabels", () => {
  test("labels far apart stay where they are", () => {
    expect(spreadLabels({ ys: [10, 50, 90], gap: 14, top: 0, bottom: 100 })).toEqual([10, 50, 90]);
  });

  test("close labels move apart by the gap and keep their order", () => {
    const placed = spreadLabels({ ys: [50, 52, 51], gap: 14, top: 0, bottom: 100 });
    const [a = 0, b = 0, c = 0] = placed;
    const sorted = placed.toSorted((x, y) => x - y);
    expect((sorted[1] ?? 0) - (sorted[0] ?? 0)).toBeGreaterThanOrEqual(14);
    expect((sorted[2] ?? 0) - (sorted[1] ?? 0)).toBeGreaterThanOrEqual(14);
    expect(a).toBeLessThan(c);
    expect(c).toBeLessThan(b);
  });

  test("a stack pushed past the bottom shifts up and stays inside", () => {
    const placed = spreadLabels({ ys: [98, 99, 100], gap: 14, top: 0, bottom: 100 });
    expect(placed).toEqual([72, 86, 100]);
  });
});

describe("fitLabel", () => {
  const measure = (text: string) => text.length * 6;
  test("a name that fits is unchanged", () => {
    expect(fitLabel({ text: "builder", width: 60, measure })).toBe("builder");
  });

  test("a longer name is cut with an ellipsis inside the width", () => {
    const text = fitLabel({ text: "reports weekly digest", width: 60, measure });
    expect(text.endsWith("…")).toBe(true);
    expect(measure(text)).toBeLessThanOrEqual(60);
  });
});
