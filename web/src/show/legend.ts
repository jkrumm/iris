import type { ChartSpec } from "../spec";

/** A legend names the series: by default a pie and a chart of several series have one; `legend` overrides it. */
export function showsLegend(spec: ChartSpec): boolean {
  return spec.legend ?? (spec.kind === "pie" || spec.series.length > 1);
}
