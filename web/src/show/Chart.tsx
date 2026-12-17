import {
  ArcElement,
  BarController,
  BarElement,
  CategoryScale,
  Chart,
  Filler,
  Legend,
  LineController,
  LineElement,
  LinearScale,
  PieController,
  PointElement,
  Tooltip,
  type ChartConfiguration,
} from "chart.js";
import { useEffect, useRef } from "react";
import type { Scheme } from "../payload";
import type { ChartSpec } from "../spec";
import { cssVar } from "../theme";
import { seriesColors, toneColor, withAlpha } from "./colors";
import { useFormat } from "./format";
import { showsLegend } from "./legend";
import { timeAxis } from "./timeAxis";

Chart.register(
  BarController,
  LineController,
  PieController,
  BarElement,
  LineElement,
  PointElement,
  ArcElement,
  CategoryScale,
  LinearScale,
  Filler,
  Legend,
  Tooltip,
);

/** Axis labels stay legible at 320 px: at most this many per axis. */
const MAX_TICKS = 5;

/** A point shows, with its tooltip, on a tap or a hover only; the hit area keeps a finger's width. */
const TAP_RADIUS = 4;
const TAP_HIT = 16;

function buildConfig(spec: ChartSpec, locale: string): ChartConfiguration {
  const colors = seriesColors();
  const muted = cssVar("--iris-muted", "#525255");
  const grid = cssVar("--iris-hairline", "#e8e8ec");
  const panel = cssVar("--iris-panel", "#f6f6fa");
  const font = {
    family: cssVar("--iris-font-body", "-apple-system, system-ui, sans-serif"),
    size: 12,
  };
  const labels = spec.x.map(String);
  const pie = spec.kind === "pie";
  const unit = spec.unit ? ` ${spec.unit}` : "";

  const timed = spec.xKind === "time";
  const times = timed ? spec.x.map((x) => Date.parse(String(x))) : [];
  const axisLabels = new Map<number, string>();

  const datasets = spec.series.map((series, index) => {
    const color = series.tone ? toneColor(series.tone) : (colors[index % colors.length] ?? muted);
    if (pie) {
      return {
        label: series.name,
        data: series.values,
        backgroundColor: labels.map((_, i) => colors[i % colors.length] ?? muted),
        borderColor: panel,
        borderWidth: 2,
      };
    }
    if (spec.kind === "bar") {
      return { label: series.name, data: series.values, backgroundColor: color, borderRadius: 3 };
    }
    if (timed) {
      return {
        label: series.name,
        data: series.values.map((value, i) => ({ x: times[i] ?? Number.NaN, y: value })),
        borderColor: color,
        backgroundColor: withAlpha(color, 0.18),
        pointBackgroundColor: color,
        pointRadius: 0,
        pointHoverRadius: TAP_RADIUS,
        pointHitRadius: TAP_HIT,
        borderWidth: 2,
        tension: 0,
        spanGaps: false,
        fill: spec.kind === "area" ? "origin" : false,
      };
    }
    return {
      label: series.name,
      data: series.values,
      borderColor: color,
      backgroundColor: withAlpha(color, 0.18),
      pointBackgroundColor: color,
      pointRadius: 2.5,
      borderWidth: 2,
      tension: 0.25,
      spanGaps: false,
      fill: spec.kind === "area" ? "origin" : false,
    };
  });

  return {
    type: pie ? "pie" : spec.kind === "bar" ? "bar" : "line",
    data: { labels, datasets: datasets },
    options: {
      animation: false,
      responsive: true,
      maintainAspectRatio: false,
      layout: { padding: 2 },
      interaction: timed ? { mode: "index", intersect: false } : undefined,
      plugins: {
        legend: {
          display: showsLegend(spec),
          position: "bottom",
          labels: { color: muted, font, boxWidth: 10, boxHeight: 10, usePointStyle: true },
        },
        tooltip: {
          callbacks: {
            title: timed
              ? (items) => {
                  const at = items[0]?.parsed.x;
                  return typeof at === "number"
                    ? new Intl.DateTimeFormat(locale, {
                        dateStyle: "medium",
                        timeStyle: "short",
                      }).format(at)
                    : "";
                }
              : undefined,
            label: (item) => {
              const value = item.parsed as number | { y: number };
              const number = typeof value === "number" ? value : value.y;
              return `${item.dataset.label ?? ""}: ${number}${unit}`;
            },
          },
        },
      },
      scales: pie
        ? {}
        : {
            x: timed
              ? {
                  type: "linear",
                  min: times[0],
                  max: times[times.length - 1],
                  grid: { color: grid },
                  ticks: {
                    color: muted,
                    font,
                    maxRotation: 0,
                    autoSkip: false,
                    callback: (value) => axisLabels.get(Number(value)) ?? "",
                  },
                  border: { color: grid },
                  // The ticks are one per day, per hour or per date, spaced so that no two labels touch.
                  afterBuildTicks: (axis) => {
                    const ticks = timeAxis({
                      from: axis.min,
                      to: axis.max,
                      width: axis.chart.width,
                      locale,
                    });
                    axisLabels.clear();
                    for (const tick of ticks) axisLabels.set(tick.value, tick.label);
                    axis.ticks = ticks.map(({ value }) => ({ value }));
                  },
                }
              : {
                  grid: { color: grid, display: spec.kind !== "bar" },
                  ticks: {
                    color: muted,
                    font,
                    maxTicksLimit: MAX_TICKS,
                    maxRotation: 0,
                    autoSkip: true,
                  },
                  border: { color: grid },
                },
            y: {
              grid: { color: grid },
              border: { display: false },
              ticks: { color: muted, font, maxTicksLimit: MAX_TICKS },
              title: { display: Boolean(spec.unit), text: spec.unit ?? "", color: muted, font },
            },
          },
    },
  };
}

/** `scheme` is a dependency only: a change rebuilds the chart so it reads the new token colors. */
export function ChartView({ spec, scheme }: { spec: ChartSpec; scheme: Scheme }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const { locale } = useFormat();
  useEffect(() => {
    if (!canvas.current) return undefined;
    const chart = new Chart(canvas.current, buildConfig(spec, locale));
    return () => chart.destroy();
    // `scheme` is not read inside: a change rebuilds the chart so it re-reads the token colors.
    // oxlint-disable-next-line react/exhaustive-effect-dependencies
  }, [spec, scheme, locale]);
  return (
    <div className={spec.xKind === "time" ? "chart chart-time" : "chart"}>
      <canvas ref={canvas} role="img" aria-label={spec.title ?? spec.series[0]?.name} />
    </div>
  );
}
