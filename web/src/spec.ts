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
export type ChartSeries = { name: string; values: (number | null)[] };
export type ChartSpec = {
  type: "chart";
  title?: string;
  kind: "bar" | "line" | "area" | "pie";
  x: (string | number)[];
  series: ChartSeries[];
  unit?: string;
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
export type CalloutSpec = {
  type: "callout";
  tone: "info" | "success" | "warning" | "danger";
  title?: string;
  body: string;
};
export type BlockSpec = TableSpec | ChartSpec | StatSpec | ListSpec | CalloutSpec;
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

const isInstant = (cell: Cell) =>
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
  if (spec.type !== "chart") return true;
  if (spec.kind === "pie" && spec.series.length !== 1) return false;
  return spec.series.every((series) => series.values.length === spec.x.length);
}

/** The typed spec, or `null` when it breaks the contract schema or its refinements. */
export function parseSpec(value: unknown): ShowSpec | null {
  if (!validator.validate(value).valid) return null;
  const spec = value as ShowSpec;
  return refinementsHold(spec) ? spec : null;
}
