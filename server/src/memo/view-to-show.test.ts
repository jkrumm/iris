import { describe, expect, it } from "bun:test";
import type { ViewAnswer, ViewBlock } from "../ports/factory-artifacts.js";
import { ShowSpec } from "./reply-artifacts.js";
import { viewToShow } from "./view-to-show.js";

const URL = "https://console.example/artifacts/artifact_1";
const ok = { status: "ok" as const, bindings: [] };

interface Block {
  type: string;
  body?: string;
  items?: Record<string, unknown>[];
  rows?: unknown[][];
  [key: string]: unknown;
}

function board(blocks: ViewBlock[], title = "Where we stand") {
  const shown = viewToShow({ title, blocks }, URL);
  if (!shown.ok) throw new Error(shown.reason);
  const spec = JSON.parse(new TextDecoder().decode(shown.bytes)) as {
    title?: string;
    blocks: Block[];
  };
  expect(ShowSpec.safeParse(spec).success).toBe(true);
  return spec;
}

describe("viewToShow", () => {
  it("maps each block kind to its show type", () => {
    const spec = board([
      { ...ok, block: "Headline", title: "Now", text: "Alpha plan is on row 3." },
      {
        ...ok,
        block: "StatRow",
        stats: [
          { label: "Alpha plan", value: 3, unit: "rows" },
          { label: "Beta plan", value: null },
          { label: "Done", value: true },
        ],
      },
      {
        ...ok,
        block: "BarList",
        title: "Rows",
        unit: "rows",
        rows: [
          { label: "Alpha plan", value: 3 },
          { label: "Beta plan", value: 5 },
        ],
      },
      {
        ...ok,
        block: "Lines",
        series: [
          {
            label: "Alpha plan",
            points: [
              { x: "mon", y: 1 },
              { x: "tue", y: 2 },
            ],
          },
          {
            label: "Beta plan",
            points: [
              { x: "tue", y: 4 },
              { x: "wed", y: 5 },
            ],
          },
        ],
      },
      { ...ok, block: "Heatmap", cells: [{ x: "a", y: "b", value: 2 }] },
    ]);
    expect(spec.title).toBe("Where we stand");
    expect(spec.blocks.map((b) => b["type"])).toEqual([
      "callout",
      "stat",
      "chart",
      "chart",
      "table",
      "list",
    ]);
    expect(spec.blocks[0]).toEqual({
      type: "callout",
      tone: "info",
      title: "Now",
      body: "Alpha plan is on row 3.",
    });
    expect(spec.blocks[1]?.["items"]).toEqual([
      { label: "Alpha plan", value: 3, unit: "rows" },
      { label: "Beta plan", value: "-" },
      { label: "Done", value: "yes" },
    ]);
    expect(spec.blocks[2]).toMatchObject({
      kind: "bar",
      x: ["Alpha plan", "Beta plan"],
      series: [{ name: "rows", values: [3, 5] }],
      unit: "rows",
    });
    expect(spec.blocks[3]).toMatchObject({
      kind: "line",
      x: ["mon", "tue", "wed"],
      series: [
        { name: "Alpha plan", values: [1, 2, null] },
        { name: "Beta plan", values: [null, 4, 5] },
      ],
    });
    expect(spec.blocks[4]).toMatchObject({ columns: ["x", "y", "value"], rows: [["a", "b", 2]] });
    expect(spec.blocks[5]).toEqual({
      type: "list",
      items: [{ text: "Open in the Console", url: URL }],
    });
  });

  it("maps a data table with kinds, short rows padded and the chain as a note", () => {
    const spec = board([
      {
        ...ok,
        block: "DataTable",
        columns: ["Plan", "Rows"],
        rows: [["Alpha plan", 3], ["Beta plan"], ["Gamma plan", null, "extra"]],
      },
      { ...ok, block: "ChainView" },
    ]);
    expect(spec.blocks[0]).toMatchObject({
      type: "table",
      columns: ["Plan", "Rows"],
      columnKinds: ["text", "number"],
      rows: [
        ["Alpha plan", 3],
        ["Beta plan", null],
        ["Gamma plan", null],
      ],
    });
    expect(spec.blocks[1]).toMatchObject({
      type: "callout",
      tone: "info",
      body: "The dependency chain is drawn in the Console.",
    });
  });

  it("draws a degraded block as a warning that names what was not read", () => {
    const spec = board([
      {
        block: "BarList",
        title: "Rows",
        status: "degraded",
        bindings: [
          { label: "Alpha plan", status: "ok" },
          { label: "Beta plan", status: "read_failed" },
          { label: "Gamma plan", status: "no_such_path" },
        ],
      },
      { block: "StatRow", status: "degraded", bindings: [] },
      { ...ok, block: "Lines" },
    ]);
    expect(spec.blocks[0]).toEqual({
      type: "callout",
      tone: "warning",
      title: "Rows",
      body: "Not read: Beta plan (read_failed), Gamma plan (no_such_path)",
    });
    expect(spec.blocks[1]).toMatchObject({ tone: "warning", title: "StatRow", body: "Not read." });
    expect(spec.blocks[2]).toMatchObject({ tone: "warning", title: "Lines" });
  });

  it("keeps five blocks and the link, naming the blocks it left out", () => {
    const text = (n: number): ViewBlock => ({ ...ok, block: "Text", text: `Block ${n}` });
    const seven = board([1, 2, 3, 4, 5, 6, 7].map(text));
    expect(seven.blocks).toHaveLength(6);
    expect(seven.blocks[4]?.["body"]).toBe("Block 5");
    expect(seven.blocks[5]?.["items"]).toEqual([
      { text: "Open in the Console", url: URL, detail: "2 more blocks are in the Console" },
    ]);
    expect(board([1, 2, 3, 4, 5, 6].map(text)).blocks[5]?.items?.[0]?.["detail"]).toBe(
      "1 more block is in the Console",
    );
  });

  it("cuts rows, columns, stats, series and titles to the show limits", () => {
    const rows = Array.from({ length: 300 }, (_, i) => [`Plan ${i}`, i]);
    const spec = board(
      [
        { ...ok, block: "DataTable", columns: Array.from({ length: 14 }, (_, i) => `C${i}`), rows },
        {
          ...ok,
          block: "StatRow",
          stats: Array.from({ length: 12 }, (_, i) => ({ label: `S${i}`, value: i })),
        },
        {
          ...ok,
          block: "Lines",
          series: Array.from({ length: 9 }, (_, i) => ({
            label: `L${i}`,
            points: Array.from({ length: 150 }, (_, j) => ({ x: j, y: j })),
          })),
        },
        { ...ok, block: "Heatmap", cells: rows.map(([x]) => ({ x: x ?? "", y: "k", value: 1 })) },
      ],
      "T".repeat(300),
    );
    expect(spec.title).toHaveLength(200);
    expect(spec.blocks[0]?.["columns"]).toHaveLength(12);
    expect(spec.blocks[0]?.["rows"]).toHaveLength(200);
    expect(spec.blocks[0]?.rows?.[0]).toHaveLength(12);
    expect(spec.blocks[1]?.["items"]).toHaveLength(8);
    expect(spec.blocks[2]?.["series"]).toHaveLength(6);
    expect(spec.blocks[2]?.["x"]).toHaveLength(100);
    expect(spec.blocks[3]?.["rows"]).toHaveLength(200);
  });

  it("answers too_large for a board over 64 KiB", () => {
    const view: ViewAnswer = {
      title: "Big",
      blocks: [
        {
          ...ok,
          block: "DataTable",
          columns: ["Plan"],
          rows: Array.from({ length: 200 }, () => ["x".repeat(400)]),
        },
      ],
    };
    expect(viewToShow(view, URL)).toEqual({ ok: false, reason: "too_large" });
  });

  it("answers bad_spec for a view the show contract refuses", () => {
    expect(viewToShow({ title: "Empty", blocks: [] }, "not a url")).toEqual({
      ok: false,
      reason: "bad_spec",
    });
  });
});
