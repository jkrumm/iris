import { describe, expect, test } from "bun:test";
import type { ChartSpec } from "../spec";
import { showsLegend } from "./legend";

const chart = (over: Partial<ChartSpec>): ChartSpec => ({
  type: "chart",
  kind: "line",
  x: ["a", "b"],
  series: [{ name: "s", values: [1, 2] }],
  ...over,
});

const three = [
  { name: "a", values: [1, 2] },
  { name: "b", values: [1, 2] },
  { name: "c", values: [1, 2] },
];

describe("showsLegend", () => {
  test("a chart of several series keeps its legend by default", () => {
    expect(showsLegend(chart({ series: three }))).toBe(true);
  });

  test("legend false hides the legend of three series", () => {
    expect(showsLegend(chart({ series: three, legend: false }))).toBe(false);
  });

  test("one series has no legend by default, and legend true shows one", () => {
    expect(showsLegend(chart({}))).toBe(false);
    expect(showsLegend(chart({ legend: true }))).toBe(true);
  });

  test("a pie keeps its legend by default and legend false hides it", () => {
    const pie = chart({ kind: "pie" });
    expect(showsLegend(pie)).toBe(true);
    expect(showsLegend({ ...pie, legend: false })).toBe(false);
  });
});
