import { Validator } from "@cfworker/json-schema";
import schema from "../../contracts/schema/artifacts.show-spec.json";

export type Cell = string | number | boolean | null;
export type Tone = "neutral" | "info" | "success" | "warning" | "danger";
export type ColumnKind = "text" | "number" | "status" | "time";
export type TableSpec = {
  type: "table";
  title?: string;
  columns: string[];
  columnKinds?: ColumnKind[];
  rows: Cell[][];
};
export type ChartSeries = { name: string; values: (number | null)[]; tone?: Tone };
export type ChartSpec = {
  type: "chart";
  title?: string;
  kind: "bar" | "line" | "area" | "pie";
  x: (string | number)[];
  /** `"time"`: every x is an instant in ascending order and the axis is a time axis. */
  xKind?: "time";
  series: ChartSeries[];
  unit?: string;
  /** Absent: a legend for a pie or a chart of several series; `false` hides it, `true` shows it. */
  legend?: boolean;
};
export type StatItem = {
  label: string;
  value: string | number;
  unit?: string;
  delta?: number;
  hint?: string;
  tone?: Tone;
  meter?: number;
  time?: string;
  timeLabel?: string;
};
export type StatSpec = { type: "stat"; title?: string; items: StatItem[] };
export type ListSpec = {
  type: "list";
  title?: string;
  ordered?: boolean;
  items: {
    text: string;
    detail?: string;
    tone?: Tone;
    value?: string;
    time?: string;
    url?: string;
  }[];
};
export type MeterCell = { value: number; text: string } | { text: string };
export type MeterRow = {
  label: string;
  tone?: Tone;
  cells: MeterCell[];
  note?: string;
  time?: string;
};
export type MetersSpec = {
  type: "meters";
  title?: string;
  columns?: string[];
  rows: MeterRow[];
};
export type CalloutSpec = {
  type: "callout";
  tone: "info" | "success" | "warning" | "danger";
  title?: string;
  body: string;
};
export type BlockSpec = TableSpec | ChartSpec | StatSpec | ListSpec | CalloutSpec | MetersSpec;
export type BoardSpec = { type: "board"; title?: string; blocks: BlockSpec[] };
export type ShowSpec = BlockSpec | BoardSpec;

const TONES: readonly string[] = ["neutral", "info", "success", "warning", "danger"];
const INSTANT = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/;

/** A status cell is `"<tone>:<label>"`: the tone and the label, or null when the cell is not one. */
export function splitStatus(cell: Cell): { tone: Tone; label: string } | null {
  if (typeof cell !== "string") return null;
  const colon = cell.indexOf(":");
  const tone = cell.slice(0, colon);
  const label = cell.slice(colon + 1);
  if (colon < 0 || label === "" || !TONES.includes(tone)) return null;
  return { tone: tone as Tone, label };
}

const isInstant = (cell: unknown): cell is string =>
  typeof cell === "string" && INSTANT.test(cell) && !Number.isNaN(Date.parse(cell));

function cellsHold(spec: TableSpec): boolean {
  const kinds = spec.columnKinds;
  if (!kinds) return true;
  if (kinds.length !== spec.columns.length) return false;
  return spec.rows.every((row) =>
    kinds.every((kind, index) => {
      const cell = row[index] ?? null;
      if (kind === "status") return splitStatus(cell) !== null;
      if (kind === "time") return cell === null || isInstant(cell);
      return true;
    }),
  );
}

// The same schema file the server exports. @cfworker/json-schema interprets it without eval or
// `new Function`, which the page's CSP (no 'unsafe-eval') would forbid.
const validator = new Validator(schema as object, "2020-12", false);

/** The zod refinements JSON Schema cannot express. */
function refinementsHold(spec: ShowSpec): boolean {
  if (spec.type === "board") return spec.blocks.every(refinementsHold);
  if (spec.type === "table") {
    return spec.rows.every((row) => row.length === spec.columns.length) && cellsHold(spec);
  }
  if (spec.type === "meters") return metersHold(spec);
  if (spec.type !== "chart") return true;
  if (spec.kind === "pie" && spec.series.length !== 1) return false;
  if (!spec.series.every((series) => series.values.length === spec.x.length)) return false;
  return (
    spec.xKind !== "time" ||
    ((spec.kind === "line" || spec.kind === "area") && ascendingInstants(spec.x))
  );
}

function ascendingInstants(x: (string | number)[]): boolean {
  let previous = Number.NEGATIVE_INFINITY;
  for (const value of x) {
    if (!isInstant(value)) return false;
    const time = Date.parse(value);
    if (time < previous) return false;
    previous = time;
  }
  return true;
}

/** Every row has as many cells as the first; the head line names each cell and the time column when a row has a time. */
function metersHold(spec: MetersSpec): boolean {
  const cells = spec.rows[0]?.cells.length ?? 0;
  if (!spec.rows.every((row) => row.cells.length === cells)) return false;
  if (!spec.columns) return true;
  return spec.columns.length === cells + (spec.rows.some((row) => row.time) ? 1 : 0);
}

/** The typed spec, or `null` when it breaks the contract schema or its refinements. */
export function parseSpec(value: unknown): ShowSpec | null {
  if (!validator.validate(value).valid) return null;
  const spec = value as ShowSpec;
  return refinementsHold(spec) ? spec : null;
}
