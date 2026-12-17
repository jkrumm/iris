import { describe, expect, test } from "bun:test";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { parseSpec } from "./spec";

const fixtureDir = join(import.meta.dir, "../../contracts/fixtures");
const specFixtures = readdirSync(fixtureDir).filter((f) => f.startsWith("artifacts.show-spec."));

const callout = { type: "callout", tone: "info", body: "b" };
const stat = (item: object) => ({ type: "stat", items: [{ label: "l", value: 1, ...item }] });
const list = (item: object) => ({ type: "list", items: [{ text: "t", ...item }] });
const table = (columnKinds: string[], row: unknown[]) => ({
  type: "table",
  columns: ["a", "b"],
  columnKinds,
  rows: [row],
});

const chart = (over: object) => ({
  type: "chart",
  kind: "bar",
  x: ["a", "b"],
  series: [{ name: "s", values: [1, 2] }],
  ...over,
});

const meters = (rows: object[], columns?: string[]) => ({
  type: "meters",
  ...(columns ? { columns } : {}),
  rows,
});

const webFixtureDir = join(import.meta.dir, "../fixtures");
const webSpecFixtures = readdirSync(webFixtureDir).filter((f) => /^show-.+\.json$/.test(f));

describe("parseSpec", () => {
  test.each(webSpecFixtures)("the page fixture %s is valid", (file) => {
    expect(parseSpec(JSON.parse(readFileSync(join(webFixtureDir, file), "utf8")))).not.toBeNull();
  });

  test("the contracts fixtures are all there", () => {
    expect(specFixtures.length).toBeGreaterThanOrEqual(12);
  });

  test.each(specFixtures)("%s is valid", (file) => {
    const value = JSON.parse(readFileSync(join(fixtureDir, file), "utf8"));
    expect(parseSpec(value)).not.toBeNull();
  });

  test.each([
    ["not an object", "table"],
    ["null", null],
    ["unknown type", { type: "gauge" }],
    ["unknown key", { type: "list", items: [{ text: "a" }], extra: 1 }],
    ["empty list", { type: "list", items: [] }],
    ["bad tone", { type: "callout", tone: "loud", body: "x" }],
    ["empty body", { type: "callout", tone: "info", body: "" }],
    ["title too long", { type: "list", title: "x".repeat(201), items: [{ text: "a" }] }],
    ["stat without items", { type: "stat" }],
    ["table row shorter than columns", { type: "table", columns: ["a", "b"], rows: [["x"]] }],
    ["table row longer than columns", { type: "table", columns: ["a"], rows: [["x", "y"]] }],
    ["object cell", { type: "table", columns: ["a"], rows: [[{}]] }],
    ["series shorter than x", chart({ series: [{ name: "s", values: [1] }] })],
    ["series longer than x", chart({ series: [{ name: "s", values: [1, 2, 3] }] })],
    [
      "second series off length",
      chart({
        series: [
          { name: "a", values: [1, 2] },
          { name: "b", values: [1] },
        ],
      }),
    ],
    [
      "pie with two series",
      chart({
        kind: "pie",
        series: [
          { name: "a", values: [1, 2] },
          { name: "b", values: [1, 2] },
        ],
      }),
    ],
    ["chart kind unknown", chart({ kind: "radar" })],
    ["string values", chart({ series: [{ name: "s", values: ["1", "2"] }] })],
    ["nested board", { type: "board", blocks: [{ type: "board", blocks: [callout] }] }],
    ["empty board", { type: "board", blocks: [] }],
    ["board of seven", { type: "board", blocks: Array.from({ length: 7 }, () => callout) }],
    ["unknown tone", stat({ tone: "loud" })],
    ["unknown x kind", chart({ xKind: "date" })],
    ["time chart over labels", chart({ xKind: "time" })],
    [
      "time chart over dates without a time",
      chart({ xKind: "time", x: ["2026-12-10", "2026-12-11"] }),
    ],
    [
      "time chart out of order",
      chart({ xKind: "time", x: ["2026-12-11T00:00:00Z", "2026-12-10T00:00:00Z"] }),
    ],
    [
      "time bar",
      chart({ kind: "bar", xKind: "time", x: ["2026-12-10T00:00:00Z", "2026-12-11T00:00:00Z"] }),
    ],
    [
      "time pie",
      chart({
        kind: "pie",
        xKind: "time",
        x: ["2026-12-10T00:00:00Z"],
        series: [{ name: "s", values: [1] }],
      }),
    ],
    ["legend not a boolean", chart({ legend: "no" })],
    ["series tone unknown", chart({ series: [{ name: "s", values: [1, 2], tone: "loud" }] })],
    ["meters without rows", meters([])],
    ["meters row without cells", meters([{ label: "a", cells: [] }])],
    ["meters value above 1", meters([{ label: "a", cells: [{ value: 1.2, text: "x" }] }])],
    ["meters value without text", meters([{ label: "a", cells: [{ value: 0.5 }] }])],
    [
      "meters rows with different cell counts",
      meters([
        { label: "a", cells: [{ text: "x" }] },
        { label: "b", cells: [{ text: "x" }, { text: "y" }] },
      ]),
    ],
    [
      "meters columns short of the cells",
      meters([{ label: "a", cells: [{ text: "x" }] }], ["a", "b"]),
    ],
    [
      "meters columns without the time column",
      meters([{ label: "a", cells: [{ text: "x" }], time: "2026-12-16T18:00:00Z" }], ["a"]),
    ],
    [
      "meters time without a zone",
      meters([{ label: "a", cells: [{ text: "x" }], time: "2026-12-16T18:00:00" }]),
    ],
    ["meter above 1", stat({ meter: 1.2 })],
    ["time without a zone", stat({ time: "2026-12-16T18:00:00" })],
    ["javascript url", list({ url: "javascript:alert(1)" })],
    ["column kinds shorter than columns", table(["text"], ["x", "y"])],
    ["status cell without a tone", table(["text", "status"], ["x", "failed"])],
    ["status cell with an unknown tone", table(["text", "status"], ["x", "loud:failed"])],
    ["status cell that is null", table(["text", "status"], ["x", null])],
    ["time cell that is no instant", table(["text", "time"], ["x", "yesterday"])],
    [
      "bad table inside a board",
      { type: "board", blocks: [table(["text", "status"], ["x", "no"])] },
    ],
  ])("rejects %s", (_name, value) => {
    expect(parseSpec(value)).toBeNull();
  });

  test("accepts a status and a time column and a board holding them", () => {
    const ok = table(["status", "time"], ["danger:failed", "2026-12-16T18:00:00+01:00"]);
    expect(parseSpec(ok)).not.toBeNull();
    expect(parseSpec({ type: "board", blocks: [ok, stat({ meter: 0 }), callout] })).not.toBeNull();
  });

  test("accepts a time chart, the two forms of meters and a board holding them", () => {
    const time = chart({
      kind: "line",
      xKind: "time",
      x: ["2026-12-10T00:00:00Z", "2026-12-10T12:00:00+01:00", "2026-12-11T00:00:00Z"],
      series: [{ name: "s", values: [1, null, 3], tone: "success" }],
    });
    const usage = meters(
      [
        {
          label: "builder",
          tone: "info",
          cells: [{ text: "no limit" }, { value: 0.01, text: "1 %" }],
          time: "2026-12-16T18:00:00Z",
        },
      ],
      ["Five hours", "Week", "Resets"],
    );
    const progress = meters([
      {
        label: "reports",
        note: "waiting",
        tone: "warning",
        cells: [{ value: 0.8, text: "31/39" }],
      },
    ]);
    for (const spec of [time, usage, progress]) expect(parseSpec(spec)).not.toBeNull();
    expect(parseSpec({ type: "board", blocks: [usage, time, progress] })).not.toBeNull();
  });

  test("accepts a pie with one series and an empty table", () => {
    expect(parseSpec(chart({ kind: "pie" }))).not.toBeNull();
    expect(parseSpec({ type: "table", columns: ["a"], rows: [] })).not.toBeNull();
  });
});
