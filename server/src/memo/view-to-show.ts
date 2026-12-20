import type { ViewAnswer, ViewBlock, ViewScalar } from "../ports/factory-artifacts.js";
import { MAX_SHOW_BYTES, ShowSpec } from "./reply-artifacts.js";

/** A board holds six blocks: the first five of a view are mapped, the sixth is the link to the Console. */
const MAPPED_BLOCKS = 5;
const MAX_ROWS = 200;
const MAX_X = 100;
const MAX_SERIES = 6;
const MAX_STATS = 8;
const MAX_COLUMNS = 12;

type Show = Record<string, unknown>;

const cut = (text: string, max: number) => text.slice(0, max);
/** A title, a label or a name: cut to `max`, absent when nothing is left. */
const clean = (text: string | undefined, max: number) => (text ? cut(text, max) : undefined);
const text = (value: ViewScalar) => (value === null ? "-" : String(value));
const withTitle = (title: string | undefined) => (title ? { title: cut(title, 200) } : {});

/** The block's own fields did not come: the factory degraded it, or it answered the block with nothing to draw. */
function notRead(block: ViewBlock): Show {
  const missing = block.bindings
    .filter((binding) => binding.status !== "ok")
    .map((binding) => `${binding.label} (${binding.status})`);
  return {
    type: "callout",
    tone: "warning",
    title: cut(block.title || block.block, 200),
    body: missing.length > 0 ? cut(`Not read: ${missing.join(", ")}`, 2000) : "Not read.",
  };
}

function mapBlock(block: ViewBlock): Show {
  if (block.status === "degraded") return notRead(block);
  const title = withTitle(block.title);
  switch (block.block) {
    case "Headline":
    case "Text":
      if (!block.text) return notRead(block);
      return { type: "callout", tone: "info", ...title, body: cut(block.text, 2000) };
    case "StatRow": {
      if (!block.stats?.length) return notRead(block);
      const items = block.stats.slice(0, MAX_STATS).map((stat) => ({
        label: cut(stat.label, 80) || "-",
        value: typeof stat.value === "boolean" ? (stat.value ? "yes" : "no") : (stat.value ?? "-"),
        ...(stat.unit ? { unit: cut(stat.unit, 16) } : {}),
      }));
      return { type: "stat", ...title, items };
    }
    case "BarList": {
      if (!block.rows?.length) return notRead(block);
      const rows = block.rows.slice(0, MAX_X);
      const name = clean(block.unit || block.title, 80) ?? "Value";
      return {
        type: "chart",
        kind: "bar",
        ...title,
        x: rows.map((row) => text(row.label)),
        series: [{ name, values: rows.map((row) => row.value) }],
        ...(block.unit ? { unit: cut(block.unit, 16) } : {}),
      };
    }
    case "Lines": {
      const series = block.series?.slice(0, MAX_SERIES);
      const x = [...new Set(block.series?.flatMap((s) => s.points.map((p) => text(p.x))))].slice(
        0,
        MAX_X,
      );
      if (!series?.length || x.length === 0) return notRead(block);
      return {
        type: "chart",
        kind: "line",
        ...title,
        x,
        series: series.map((line) => {
          const points = new Map(line.points.map((point) => [text(point.x), point.y]));
          return {
            name: clean(line.label, 80) ?? "Series",
            values: x.map((key) => points.get(key) ?? null),
          };
        }),
      };
    }
    case "Heatmap":
      if (!block.cells?.length) return notRead(block);
      return {
        type: "table",
        ...title,
        columns: ["x", "y", "value"],
        rows: block.cells.slice(0, MAX_ROWS).map((cell) => [cell.x, cell.y, cell.value]),
      };
    case "DataTable": {
      if (!block.columns?.length) return notRead(block);
      const columns = block.columns.slice(0, MAX_COLUMNS);
      const rows = (block.rows ?? [])
        .slice(0, MAX_ROWS)
        .map((row) => columns.map((_, i) => row[i] ?? null));
      return {
        type: "table",
        ...title,
        columns: columns.map((name) => cut(name, 80) || "-"),
        columnKinds: columns.map((_, i) =>
          rows.every((row) => row[i] === null || typeof row[i] === "number") ? "number" : "text",
        ),
        rows,
      };
    }
    case "ChainView":
      return {
        type: "callout",
        tone: "info",
        ...title,
        body: "The dependency chain is drawn in the Console.",
      };
  }
}

/**
 * A resolved factory view as an `iris-show` board of Iris's own types: the first five blocks one to one, then a link to the
 * Console (naming the blocks left out). The figures are those the view carries; nothing is read here. The board is checked
 * against `ShowSpec` and `MAX_SHOW_BYTES`, so a result that is `ok` is a spec the clients render.
 */
export function viewToShow(
  view: ViewAnswer,
  consoleUrl: string,
): { ok: true; bytes: Uint8Array } | { ok: false; reason: "too_large" | "bad_spec" } {
  const left = view.blocks.length - MAPPED_BLOCKS;
  const link = {
    type: "list",
    items: [
      {
        text: "Open in the Console",
        url: consoleUrl,
        ...(left > 0
          ? {
              detail:
                left === 1
                  ? "1 more block is in the Console"
                  : `${left} more blocks are in the Console`,
            }
          : {}),
      },
    ],
  };
  const board = {
    type: "board",
    ...withTitle(view.title),
    blocks: [...view.blocks.slice(0, MAPPED_BLOCKS).map(mapBlock), link],
  };
  if (!ShowSpec.safeParse(board).success) return { ok: false, reason: "bad_spec" };
  const bytes = new TextEncoder().encode(JSON.stringify(board));
  if (bytes.byteLength > MAX_SHOW_BYTES) return { ok: false, reason: "too_large" };
  return { ok: true, bytes };
}
