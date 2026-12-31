import { IntlScope } from "basalt-ui";
import { Bars, Lines, Waffle, type SeriesColor } from "basalt-ui/charts";
import { useLayoutEffect, useRef, useState, type ReactNode } from "react";
import type { ChartSeries, ChartSpec, Tone } from "../spec";
import { formatNumber, useFormat } from "./format";
import { timeAxis } from "./timeAxis";

/** A pie of more parts than this is bars: a waffle's cells stop being countable. */
const MAX_WAFFLE_PARTS = 8;

/** A time chart is a line under its meter rows, not a page of its own. */
const HEIGHT = 220;
const TIME_HEIGHT = 170;

const TONE_TOKENS: Record<Tone, string> = {
  neutral: "--basalt-ink-muted",
  info: "--basalt-brand",
  success: "--basalt-good",
  warning: "--basalt-warn",
  danger: "--basalt-bad",
};

/** The token follows the page's scheme by itself, so both sides of the pair are the same. */
function toneColor(tone: Tone): SeriesColor {
  const color = `var(${TONE_TOKENS[tone]})`;
  return { light: color, dark: color };
}

/** A row of the data: its place on the x axis, since labels may repeat. */
type Row = { at: number };

/** What every series carries, whatever its mark. */
function seriesBase(spec: ChartSpec, series: ChartSeries, index: number, locale: string) {
  const unit = spec.unit ? ` ${spec.unit}` : "";
  return {
    key: String(index),
    label: series.name,
    y: (row: Row) => series.values[row.at] ?? null,
    format: (value: number) => `${formatNumber(value, locale)}${unit}`,
    ...(series.tone ? { color: toneColor(series.tone) } : {}),
    ...(spec.legend === false ? { legend: false as const } : {}),
  };
}

/** The x axis over the rows: instants with the ticks of `timeAxis`, else the row's label. */
function xAxis(spec: ChartSpec, width: number, locale: string, timeZone: string) {
  if (spec.xKind !== "time") {
    return {
      value: (row: Row) => String(row.at),
      format: (at: string | number | Date) => String(spec.x[Number(at)] ?? ""),
    };
  }
  const times = spec.x.map((x) => Date.parse(String(x)));
  const ticks = timeAxis({
    from: times[0] ?? 0,
    to: times[times.length - 1] ?? 0,
    width,
    locale,
    timeZone,
  });
  const labels = new Map(ticks.map((tick) => [tick.value, tick.label]));
  const full = new Intl.DateTimeFormat(locale, {
    dateStyle: "medium",
    timeStyle: "short",
    timeZone,
  });
  return {
    value: (row: Row) => new Date(times[row.at] ?? Number.NaN),
    format: (at: string | number | Date) => full.format(new Date(at)),
    tickFormat: (at: string | number | Date) => labels.get(new Date(at).getTime()) ?? "",
    ticks: ticks.map((tick) => new Date(tick.value)),
  };
}

/** A pie's one series as countable parts of a whole. */
function Parts({ spec, label }: { spec: ChartSpec; label: string }) {
  const { locale } = useFormat();
  const series = spec.series[0];
  const unit = spec.unit ? ` ${spec.unit}` : "";
  return (
    <Waffle
      label={label}
      data={spec.x.map((x, at) => ({ at, name: String(x) }))}
      id={(part) => String(part.at)}
      name={(part) => part.name}
      value={(part) => series?.values[part.at] ?? null}
      format={(value) => `${formatNumber(value, locale)}${unit}`}
      height={HEIGHT}
    />
  );
}

function Plot({ spec, width, timeZone }: { spec: ChartSpec; width: number; timeZone: string }) {
  const { locale } = useFormat();
  const label = spec.title ?? spec.series[0]?.name ?? "";
  if (spec.kind === "pie" && spec.x.length <= MAX_WAFFLE_PARTS) {
    return <Parts spec={spec} label={label} />;
  }
  const rows: Row[] = spec.x.map((_, at) => ({ at }));
  const shared = {
    label,
    data: rows,
    x: xAxis(spec, width, locale, timeZone),
    height: spec.xKind === "time" ? TIME_HEIGHT : HEIGHT,
    renderer: "svg" as const,
  };
  const y = spec.unit ? { title: spec.unit } : {};
  const bases = spec.series.map((series, index) => seriesBase(spec, series, index, locale));
  if (spec.kind === "bar" || spec.kind === "pie") {
    return (
      <Bars
        {...shared}
        y={y}
        layout="grouped"
        series={bases.map((base) => ({ ...base, mark: "bar" as const }))}
      />
    );
  }
  const area = spec.kind === "area";
  // Without a legend, several lines are told apart by their names at their ends.
  const endNames = spec.legend === false && spec.series.length > 1;
  return (
    <Lines
      {...shared}
      y={area ? { ...y, domain: { floor: 0 } } : y}
      naming={endNames ? "endLabels" : spec.legend ? "legend" : "auto"}
      series={bases.map((base) => ({
        ...base,
        mark: "line" as const,
        ...(area ? { area: "fade" as const } : {}),
      }))}
    />
  );
}

/** The chart's width in px, known before the first paint; a time axis spaces its ticks by it. */
function useWidth() {
  const ref = useRef<HTMLDivElement>(null);
  const [width, setWidth] = useState(0);
  useLayoutEffect(() => {
    const node = ref.current;
    if (!node) return undefined;
    const measure = () => setWidth(node.clientWidth);
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(node);
    return () => observer.disconnect();
  }, []);
  return { ref, width };
}

export function ChartView({ spec }: { spec: ChartSpec }): ReactNode {
  const { locale } = useFormat();
  const { ref, width } = useWidth();
  const timeZone = new Intl.DateTimeFormat().resolvedOptions().timeZone;
  return (
    <div ref={ref} className="chart">
      <IntlScope locale={locale} timeZone={timeZone}>
        <Plot spec={spec} width={width} timeZone={timeZone} />
      </IntlScope>
    </div>
  );
}
