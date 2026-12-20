import { describe, expect, it } from "bun:test";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import type { FactoryArtifacts } from "../ports/factory-artifacts.js";
import { fakeAssetStore, fakeDiagramRenderer, fakeSpeechCache } from "../ports/fakes.js";
import {
  MAX_ARTIFACTS,
  MAX_DOC_BYTES,
  MAX_FACTORY_DOC_BYTES,
  MAX_SHOW_BYTES,
  ShowSpec,
  artifactContentType,
  extractReplyArtifacts,
  parseDocInfo,
  readArtifact,
} from "./reply-artifacts.js";
import { PURGE_AFTER_MS } from "./memo.js";
import { createAudioRetention } from "./audio-retention.js";
import { createPurger } from "./purge.js";
import { createReplyAssets, extractFences } from "./reply-assets.js";
import {
  captureLogs,
  fakeAudio,
  fakeFactoryArtifacts,
  markFailed,
  seedMemo,
  testStore,
  transition,
} from "./test-support.js";

const fence = (info: string, body: string) => `\`\`\`${info}\n${body}\n\`\`\``;
const show = (spec: unknown) => fence("iris-show", JSON.stringify(spec));
const decode = (bytes: Uint8Array) => new TextDecoder().decode(bytes);

const TABLE = { type: "table", columns: ["a", "b"], rows: [[1, "x"]] };
const MEMO_ID = "memo-1";
const extract = (replyText: string) => extractReplyArtifacts({ memoId: MEMO_ID, replyText });

describe("extractFences", () => {
  it("returns lang (lower-cased first word), the rest of the info string and the source of every top-level fence", () => {
    const reply = [
      '```iris-doc title="Q3  plan" format=html',
      "<p>x</p>",
      "```",
      "",
      "~~~TS",
      "const x = 1;",
      "~~~",
    ].join("\n");
    expect(extractFences(reply)).toEqual([
      { lang: "iris-doc", info: 'title="Q3  plan" format=html', source: "<p>x</p>" },
      { lang: "ts", info: "", source: "const x = 1;" },
    ]);
  });
});

describe("ShowSpec", () => {
  const valid: Record<string, unknown> = {
    table: TABLE,
    "chart bar": {
      type: "chart",
      kind: "bar",
      x: ["a", 2],
      series: [{ name: "s", values: [1, null] }],
    },
    "chart pie": { type: "chart", kind: "pie", x: ["a"], series: [{ name: "s", values: [1] }] },
    stat: { type: "stat", items: [{ label: "l", value: 1, unit: "s", delta: -2, hint: "h" }] },
    list: { type: "list", ordered: true, items: [{ text: "t", detail: "d" }] },
    callout: { type: "callout", tone: "danger", title: "t", body: "b" },
    "stat with tone, meter and time": {
      type: "stat",
      items: [
        {
          label: "l",
          value: 1,
          tone: "neutral",
          meter: 1,
          time: "2026-12-16T18:00:00.250+01:00",
          timeLabel: "resets",
        },
      ],
    },
    "list with tone, value, time and url": {
      type: "list",
      items: [
        {
          text: "t",
          tone: "info",
          value: "ok",
          time: "2026-12-16T18:00:00Z",
          url: "http://example.com",
        },
      ],
    },
    "table with column kinds": {
      type: "table",
      columns: ["a", "b", "c", "d"],
      columnKinds: ["text", "number", "status", "time"],
      rows: [
        ["x", 1, "danger:failed", "2026-12-16T18:00:00Z"],
        ["y", null, "neutral:a:b", null],
      ],
    },
    "chart with the legend off": {
      type: "chart",
      kind: "line",
      x: [1, 2],
      series: [
        { name: "a", values: [1, 2] },
        { name: "b", values: [1, 2] },
        { name: "c", values: [1, 2] },
      ],
      legend: false,
    },
    "time chart with series tones": {
      type: "chart",
      kind: "line",
      xKind: "time",
      x: ["2026-12-10T00:00:00Z", "2026-12-10T12:00:00+01:00", "2026-12-11T00:00:00Z"],
      series: [{ name: "builder", values: [1, null, 3], tone: "success" }],
    },
    "meters with a head line, a text-only cell and a time": {
      type: "meters",
      columns: ["Five hours", "Week", "Resets"],
      rows: [
        {
          label: "builder",
          tone: "info",
          cells: [{ text: "no limit" }, { value: 0.01, text: "1 %" }],
          time: "2026-12-16T18:00:00Z",
        },
      ],
    },
    "progress meters with a note": {
      type: "meters",
      rows: [
        {
          label: "reports",
          note: "waiting for you",
          tone: "warning",
          cells: [{ value: 0.8, text: "31/39" }],
        },
      ],
    },
    "board of every other type": {
      type: "board",
      title: "t",
      blocks: [TABLE, { type: "callout", tone: "info", body: "b" }],
    },
  };

  for (const [name, spec] of Object.entries(valid)) {
    it(`accepts a ${name}`, () => {
      expect(ShowSpec.safeParse(spec).success).toBe(true);
    });
  }

  it("rejects unknown keys, ragged rows and series, a pie with two series and an over-long title", () => {
    const bad = [
      { ...TABLE, extra: 1 },
      { ...TABLE, rows: [[1]] },
      { ...TABLE, title: "x".repeat(201) },
      { ...TABLE, columns: [] },
      { type: "chart", kind: "line", x: [1, 2], series: [{ name: "s", values: [1] }] },
      {
        type: "chart",
        kind: "pie",
        x: [1],
        series: [
          { name: "a", values: [1] },
          { name: "b", values: [1] },
        ],
      },
      { type: "callout", tone: "loud", body: "b" },
      { type: "nope" },
      { type: "chart", kind: "line", xKind: "date", x: [1], series: [{ name: "s", values: [1] }] },
      {
        type: "chart",
        kind: "bar",
        xKind: "time",
        x: ["2026-12-10T00:00:00Z"],
        series: [{ name: "s", values: [1] }],
      },
      { type: "chart", kind: "line", xKind: "time", x: [1], series: [{ name: "s", values: [1] }] },
      {
        type: "chart",
        kind: "line",
        xKind: "time",
        x: ["2026-12-10", "2026-12-11"],
        series: [{ name: "s", values: [1, 2] }],
      },
      {
        type: "chart",
        kind: "line",
        xKind: "time",
        x: ["2026-12-11T00:00:00Z", "2026-12-10T00:00:00Z"],
        series: [{ name: "s", values: [1, 2] }],
      },
      {
        type: "chart",
        kind: "pie",
        xKind: "time",
        x: ["2026-12-10T00:00:00Z"],
        series: [{ name: "s", values: [1] }],
      },
      { type: "chart", kind: "line", x: [1], series: [{ name: "s", values: [1], tone: "loud" }] },
      { type: "meters", rows: [] },
      { type: "meters", rows: [{ label: "a", cells: [] }] },
      { type: "meters", rows: [{ label: "a", cells: [{ value: 1.2, text: "x" }] }] },
      { type: "meters", rows: [{ label: "a", cells: [{ value: 0.5 }] }] },
      { type: "meters", rows: [{ label: "a", cells: [{ text: "x", extra: 1 }] }] },
      {
        type: "meters",
        rows: [{ label: "a", cells: [{ text: "x" }], time: "2026-12-16T18:00:00" }],
      },
      {
        type: "meters",
        rows: [
          { label: "a", cells: [{ text: "x" }] },
          { label: "b", cells: [{ text: "x" }, { text: "y" }] },
        ],
      },
      { type: "meters", columns: ["a", "b"], rows: [{ label: "a", cells: [{ text: "x" }] }] },
      {
        type: "meters",
        columns: ["a"],
        rows: [{ label: "a", cells: [{ text: "x" }], time: "2026-12-16T18:00:00Z" }],
      },
    ];
    for (const spec of bad) expect(ShowSpec.safeParse(spec).success).toBe(false);
  });

  it("refuses a nested board, a board of 0 or 7 blocks, an unknown tone and a meter outside 0..1", () => {
    const stat = (item: object) => ({ type: "stat", items: [{ label: "l", value: 1, ...item }] });
    const callout = { type: "callout", tone: "info", body: "b" };
    const bad = [
      { type: "board", blocks: [{ type: "board", blocks: [callout] }] },
      { type: "board", blocks: [] },
      { type: "board", blocks: Array.from({ length: 7 }, () => callout) },
      { type: "board", blocks: [callout], extra: 1 },
      { type: "board", blocks: [{ ...callout, extra: 1 }] },
      stat({ tone: "loud" }),
      { type: "list", items: [{ text: "t", tone: "loud" }] },
      { type: "callout", tone: "neutral", body: "b" },
      stat({ meter: 1.2 }),
      stat({ meter: -0.1 }),
      stat({ timeLabel: "" }),
      stat({ timeLabel: "x".repeat(41) }),
      stat({ time: "2026-12-16T18:00:00" }),
      stat({ time: "2026-12-16" }),
      stat({ time: "2026-13-16T18:00:00Z" }),
      { type: "list", items: [{ text: "t", value: "" }] },
      { type: "list", items: [{ text: "t", value: "x".repeat(41) }] },
      { type: "list", items: [{ text: "t", time: "soon" }] },
    ];
    for (const spec of bad) expect(ShowSpec.safeParse(spec).success).toBe(false);
  });

  it("refuses a url that is not http or https", () => {
    const list = (url: string) => ({ type: "list", items: [{ text: "t", url }] });
    for (const url of [
      "javascript:alert(1)",
      "data:text/html,x",
      "ftp://example.com",
      "file:///etc/passwd",
      "//example.com",
      "example.com",
      "https://",
      "https://exa mple.com",
    ]) {
      expect([url, ShowSpec.safeParse(list(url)).success]).toEqual([url, false]);
    }
    expect(ShowSpec.safeParse(list("https://example.com/a?b=c")).success).toBe(true);
  });

  it("checks column kinds: a length that differs, a status cell that is not tone:label, a time cell that is not an instant", () => {
    const table = (columnKinds: string[], row: unknown[]) => ({
      type: "table",
      columns: ["a", "b"],
      columnKinds,
      rows: [row],
    });
    const bad = [
      table(["text"], ["x", "y"]),
      table(["text", "text", "text"], ["x", "y"]),
      table(["text", "loud"], ["x", "y"]),
      table(["text", "status"], ["x", "failed"]),
      table(["text", "status"], ["x", "loud:failed"]),
      table(["text", "status"], ["x", "danger:"]),
      table(["text", "status"], ["x", null]),
      table(["text", "status"], ["x", 1]),
      table(["text", "time"], ["x", "yesterday"]),
      table(["text", "time"], ["x", 5]),
    ];
    for (const spec of bad) expect(ShowSpec.safeParse(spec).success).toBe(false);
    const ok = [
      table(["status", "number"], ["warning:late", 1]),
      table(["text", "time"], ["x", null]),
    ];
    for (const spec of ok) expect(ShowSpec.safeParse(spec).success).toBe(true);
  });

  it("checks a table inside a board against its own refinements", () => {
    const table = { type: "table", columns: ["a"], columnKinds: ["status"], rows: [["nope"]] };
    expect(ShowSpec.safeParse({ type: "board", blocks: [table] }).success).toBe(false);
  });

  it("parses every spec fixture from before the board unchanged", () => {
    const dir = join(import.meta.dir, "../../../contracts/fixtures");
    const names = [
      "callout",
      "chart-area",
      "chart-bar",
      "chart-line",
      "chart-pie",
      "list",
      "stat",
      "table",
    ];
    for (const name of names) {
      const raw = readFileSync(join(dir, `artifacts.show-spec.${name}.json`), "utf8");
      const parsed = ShowSpec.safeParse(JSON.parse(raw));
      expect([name, parsed.success]).toEqual([name, true]);
      expect(JSON.stringify(parsed.data)).toBe(JSON.stringify(JSON.parse(raw)));
    }
  });

  it("accepts every show fixture of the contract, so zod and the exported schema cannot drift", () => {
    const dir = join(import.meta.dir, "../../../contracts/fixtures");
    const files = readdirSync(dir).filter((f) => f.startsWith("artifacts.show-spec."));
    expect(files.length).toBeGreaterThanOrEqual(12);
    for (const file of files) {
      const parsed = ShowSpec.safeParse(JSON.parse(readFileSync(join(dir, file), "utf8")));
      expect([file, parsed.success]).toEqual([file, true]);
    }
  });
});

describe("parseDocInfo", () => {
  it("defaults to markdown and reads quoted and bare values", () => {
    expect(parseDocInfo("")).toEqual({ title: null, format: "markdown" });
    expect(parseDocInfo('title="Q3 plan" format=html')).toEqual({
      title: "Q3 plan",
      format: "html",
    });
    expect(parseDocInfo("title=Plan")).toEqual({ title: "Plan", format: "markdown" });
  });

  it("refuses an unknown key or format, a repeated key, an empty or long title and malformed pairs", () => {
    for (const info of [
      "color=red",
      "format=pdf",
      "format=html format=html",
      'title=""',
      `title="${"x".repeat(201)}"`,
      'title="open',
      'title="a"b',
      "title",
      "=x",
    ]) {
      expect([info, parseDocInfo(info)]).toEqual([info, null]);
    }
  });
});

const REF = "artifact_01a2b3c4-0123-4abc-8def-0123456789ab";
const REF_2 = "artifact_11111111-2222-4333-8444-555555555555";

describe("parseDocInfo artifact=", () => {
  it("accepts an artifact id alone", () => {
    expect(parseDocInfo(`artifact=${REF}`)).toEqual({ artifact: REF });
    expect(parseDocInfo(`artifact="${REF}"`)).toEqual({ artifact: REF });
  });

  it("rejects a malformed id and artifact with title or format", () => {
    for (const info of [
      "artifact=",
      "artifact=artifact_1234",
      "artifact=01a2b3c4-0123-4abc-8def-0123456789ab",
      `artifact=${REF.toUpperCase()}`,
      `artifact=${REF}0`,
      `artifact=x${REF}`,
      `artifact=${REF} format=html`,
      `artifact=${REF} format=markdown`,
      `title=T artifact=${REF}`,
      `artifact=${REF} artifact=${REF}`,
    ]) {
      expect([info, parseDocInfo(info)]).toEqual([info, null]);
    }
  });
});

describe("artifactContentType", () => {
  it("maps kind and format", () => {
    expect(artifactContentType({ kind: "show", format: null })).toBe("application/json");
    expect(artifactContentType({ kind: "doc", format: "markdown" })).toBe(
      "text/markdown; charset=utf-8",
    );
    expect(artifactContentType({ kind: "doc", format: "html" })).toBe("text/html; charset=utf-8");
  });
});

describe("extractReplyArtifacts", () => {
  it("stores a show spec as normalised JSON and a doc as its body, with titles from the spec and the info string", async () => {
    const { result, lines } = await captureLogs(async () =>
      extract(
        [
          show({ ...TABLE, title: "T" }),
          fence('iris-doc title="Plan" format=html', "<h1>Hi</h1>\n"),
          fence("iris-doc", "# md"),
        ].join("\n\n"),
      ),
    );
    expect(lines).toEqual([]);
    expect(result.map((a) => [a.kind, a.index, a.title, a.format])).toEqual([
      ["show", 0, "T", null],
      ["doc", 0, "Plan", "html"],
      ["doc", 1, null, "markdown"],
    ]);
    expect(JSON.parse(decode(result[0]?.bytes ?? new Uint8Array()))).toEqual({
      ...TABLE,
      title: "T",
    });
    expect(decode(result[1]?.bytes ?? new Uint8Array())).toBe("<h1>Hi</h1>\n");
  });

  it("logs each refusal reason without content and keeps the fence a code block", async () => {
    const reply = [
      fence("iris-show", "x".repeat(MAX_SHOW_BYTES + 1)),
      fence("iris-show", "{not json"),
      show({ ...TABLE, rows: [[1]], secret: "do-not-log" }),
      fence("iris-doc color=red", "body"),
      fence("iris-doc", "  \n "),
      fence("iris-doc", "x".repeat(MAX_DOC_BYTES + 1)),
    ].join("\n\n");
    const { result, lines } = await captureLogs(async () => extract(reply));
    expect(result).toEqual([]);
    const invalid = lines.filter((l) => l["event"] === "reply.artifact_invalid");
    expect(invalid.map((l) => [l["kind"], l["index"], l["reason"]])).toEqual([
      ["show", 0, "too_large"],
      ["show", 1, "bad_json"],
      ["show", 2, "bad_spec"],
      ["doc", 0, "bad_info"],
      ["doc", 1, "empty"],
      ["doc", 2, "too_large"],
    ]);
    expect(invalid.every((l) => l["memo_id"] === MEMO_ID)).toBe(true);
    const spec = invalid[2];
    expect(spec?.["issues"]).toEqual(
      expect.arrayContaining([
        { path: "rows.0", code: "custom" },
        { path: "", code: "unrecognized_keys" },
      ]),
    );
    expect(JSON.stringify(lines)).not.toContain("do-not-log");
  });

  it("returns an artifact fence as a ref entry without bytes, whatever its body, and logs nothing", async () => {
    const reply = [
      fence(`iris-doc artifact=${REF}`, ""),
      fence(`iris-doc artifact=${REF_2}`, "ignored text"),
    ].join("\n\n");
    const { result, lines } = await captureLogs(async () => extract(reply));
    expect(lines).toEqual([]);
    expect(result).toEqual([
      { index: 0, kind: "doc", ref: REF },
      { index: 1, kind: "doc", ref: REF_2 },
    ]);
  });

  it("logs bad_info for a malformed id or artifact with a format, and keeps the index of later fences", async () => {
    const reply = [
      fence("iris-doc artifact=nope", ""),
      fence(`iris-doc artifact=${REF} format=html`, ""),
      fence(`iris-doc artifact=${REF}`, ""),
    ].join("\n\n");
    const { result, lines } = await captureLogs(async () => extract(reply));
    expect(result).toEqual([{ index: 2, kind: "doc", ref: REF }]);
    expect(
      lines
        .filter((l) => l["event"] === "reply.artifact_invalid")
        .map((l) => [l["index"], l["reason"]]),
    ).toEqual([
      [0, "bad_info"],
      [1, "bad_info"],
    ]);
  });

  it("readArtifact accepts a ref fence with an empty body and no title", () => {
    expect(readArtifact({ kind: "doc", info: `artifact=${REF}`, source: "" })).toEqual({
      title: null,
    });
    expect(readArtifact({ kind: "doc", info: "artifact=bad", source: "" })).toBeNull();
  });

  it("counts the index among the fences of its kind, invalid ones included", async () => {
    const reply = [show({ type: "bad" }), fence("iris-doc", "ok"), show(TABLE)].join("\n\n");
    const { result } = await captureLogs(async () => extract(reply));
    expect(result.map((a) => [a.kind, a.index])).toEqual([
      ["show", 1],
      ["doc", 0],
    ]);
  });

  it(`takes at most ${MAX_ARTIFACTS} per kind and logs reply.artifacts_capped`, async () => {
    const reply = Array.from({ length: MAX_ARTIFACTS + 3 }, () => show(TABLE)).join("\n\n");
    const { result, lines } = await captureLogs(async () => extract(reply));
    expect(result).toHaveLength(MAX_ARTIFACTS);
    expect(lines).toEqual([
      expect.objectContaining({
        event: "reply.artifacts_capped",
        memo_id: MEMO_ID,
        kind: "show",
        total: MAX_ARTIFACTS + 3,
        cap: MAX_ARTIFACTS,
      }),
    ]);
  });

  it("ignores a fence nested in another fenced block and the iris routing block", async () => {
    const nested = `\`\`\`\`markdown\n${show(TABLE)}\n\`\`\`\``;
    const routing = fence("iris", '{"kind":"note","headline":"h"}');
    const { result, lines } = await captureLogs(async () => extract(`${nested}\n\n${routing}`));
    expect(result).toEqual([]);
    expect(lines).toEqual([]);
  });
});

function setup(factory?: FactoryArtifacts) {
  const { store, db, clock } = testStore();
  const assets = fakeAssetStore();
  const replies = createReplyAssets({
    store,
    assets,
    renderer: fakeDiagramRenderer(),
    ...(factory && { factory }),
  });
  const { id } = seedMemo(store, "acted");
  const artifacts = () => store.getMemo(id)?.replyArtifacts ?? [];
  const render = async (replyText: string) => {
    await replies.sync({ memoId: id, replyText });
    store.completeStep({ id, step: "act", from: "acted", to: "acted", patch: { replyText } });
    await replies.idle();
  };
  return { store, db, clock, assets, replies, id, artifacts, render };
}

describe("artifact lifecycle", () => {
  it("commits the artifacts with the reply, invisible until then, kind then index", async () => {
    const { store, id, replies, artifacts, assets } = setup();
    const replyText = [fence("iris-doc title=D", "# d"), show(TABLE)].join("\n\n");
    await replies.sync({ memoId: id, replyText });
    expect(artifacts()).toEqual([]);
    store.completeStep({ id, step: "act", from: "acted", to: "acted", patch: { replyText } });
    await replies.idle();
    expect(artifacts().map((a) => [a.kind, a.index, a.title, a.format])).toEqual([
      ["show", 0, null, null],
      ["doc", 0, "D", "markdown"],
    ]);
    expect(assets.files.size).toBe(2);
    const doc = artifacts()[1];
    expect(store.getReplyArtifact(id, doc?.id ?? "")).toEqual(doc ?? null);
    expect(doc?.bytes).toBe(3);
  });

  it("drops one artifact whose file cannot be stored (reply.store_failed) and keeps the rest", async () => {
    const { store, id, artifacts } = setup();
    const files = fakeAssetStore();
    let puts = 0;
    const flaky = {
      ...files,
      put: async (params: Parameters<typeof files.put>[0]) => {
        if (++puts === 1) throw new Error("disk full");
        await files.put(params);
      },
    };
    const replies = createReplyAssets({ store, assets: flaky, renderer: fakeDiagramRenderer() });
    const replyText = [show(TABLE), fence("iris-doc", "ok")].join("\n\n");
    const { lines } = await captureLogs(async () => {
      await replies.sync({ memoId: id, replyText });
      store.completeStep({ id, step: "act", from: "acted", to: "acted", patch: { replyText } });
      await replies.idle();
    });
    expect(artifacts().map((a) => a.kind)).toEqual(["doc"]);
    expect(files.files.size).toBe(1);
    expect(lines.find((l) => l["event"] === "reply.store_failed")).toMatchObject({
      memo_id: id,
      kind: "show",
      index: 0,
    });
  });

  it("a retry from act with another reply prunes the old artifact files and the new ones are served", async () => {
    const { store, id, render, artifacts, assets } = setup();
    await render(show(TABLE));
    const old = artifacts().map((a) => a.id);
    expect(old).toHaveLength(1);

    markFailed(store, { id, step: "act", error: "boom" });
    store.resetForRetry({ id, from: "act" });
    expect(artifacts()).toEqual([]);
    transition(store, { id, from: "transcribed", to: "acted" });
    await render(fence("iris-doc", "new"));
    const fresh = artifacts().map((a) => a.id);
    expect(fresh).toHaveLength(1);
    expect(fresh).not.toEqual(old);
    expect([...assets.files.keys()].map((k) => k.split("/").at(-1))).toEqual(fresh);
    expect(await assets.read({ memoId: id, assetId: old[0] ?? "" })).toBeNull();
  });

  it("the purge removes the artifact rows and files", async () => {
    const { store, db, clock, id, render, assets } = setup();
    await render(show(TABLE));
    store.markDeleted({ id, at: clock.now().toISOString() });
    clock.advance(PURGE_AFTER_MS);
    const audio = fakeAudio();
    const purger = createPurger({
      store,
      audio,
      speechCache: fakeSpeechCache(),
      assets,
      retention: createAudioRetention({ store, audio, clock }),
      clock,
    });
    expect(await purger.sweep()).toEqual([id]);
    expect(assets.files.size).toBe(0);
    expect(db.query("SELECT * FROM reply_artifacts WHERE memo_id = ?").all(id)).toEqual([]);
  });

  it("the sweep keeps committed and held artifact files and removes orphans", async () => {
    const { replies, assets, id, store, artifacts } = setup();
    const replyText = show(TABLE);
    await replies.sync({ memoId: id, replyText });
    const held = [...assets.files.keys()].map((k) => k.split("/").at(-1) ?? "");
    // Staged and not yet committed: held, not an orphan.
    expect(await replies.sweep()).toBe(0);
    expect(assets.files.size).toBe(1);

    store.completeStep({ id, step: "act", from: "acted", to: "acted", patch: { replyText } });
    await replies.idle();
    await assets.put({ memoId: id, assetId: "orphan", bytes: new Uint8Array([1]) });
    expect(await replies.sweep()).toBe(1);
    expect(artifacts().map((a) => a.id)).toEqual(held);
    expect(assets.files.size).toBe(1);
  });

  it("the boot backfill leaves artifacts alone: a committed reply without them gets none", async () => {
    const { store, id, replies, artifacts, assets } = setup();
    const replyText = `${show(TABLE)}\n\n\`\`\`mermaid\nA-->B\n\`\`\``;
    store.completeStep({ id, step: "act", from: "acted", to: "acted", patch: { replyText } });
    expect(await replies.backfill()).toBe(1);
    expect(artifacts()).toEqual([]);
    expect(store.getMemo(id)?.replyBlocks).toHaveLength(1);
    expect(assets.files.size).toBe(4);
  });
});

describe("factory artifact references", () => {
  const bytesOf = (n: number) => new Uint8Array(n).fill(0x61);
  const ref = (id = REF) => fence(`iris-doc artifact=${id}`, "");
  const html = (n: number) => ({ title: "Report", format: "html" as const, bytes: bytesOf(n) });

  it("stores an 803 KB html artifact whole, listed by size with the factory's title and format", async () => {
    const factory = fakeFactoryArtifacts({ [REF]: { ...html(803_161), title: "Run report" } });
    const { id, render, artifacts, assets } = setup(factory);
    await render(ref());
    expect(factory.reads).toEqual([REF]);
    const [doc] = artifacts();
    expect(doc).toMatchObject({
      index: 0,
      kind: "doc",
      title: "Run report",
      format: "html",
      bytes: 803_161,
    });
    expect((await assets.read({ memoId: id, assetId: doc?.id ?? "" }))?.byteLength).toBe(803_161);
  });

  it("cuts the factory's title to 200 characters", async () => {
    const factory = fakeFactoryArtifacts({ [REF]: { ...html(10), title: "t".repeat(300) } });
    const { render, artifacts } = setup(factory);
    await render(ref());
    expect(artifacts()[0]?.title).toBe("t".repeat(200));
  });

  it("stores exactly the cap and a stub with the Console link one byte over", async () => {
    const factory = fakeFactoryArtifacts({
      [REF]: html(MAX_FACTORY_DOC_BYTES),
      [REF_2]: html(MAX_FACTORY_DOC_BYTES + 1),
    });
    const { id, render, artifacts, assets } = setup(factory);
    await render([ref(), ref(REF_2)].join("\n\n"));
    const [whole, stub] = artifacts();
    expect(whole).toMatchObject({ index: 0, format: "html", bytes: MAX_FACTORY_DOC_BYTES });
    expect(stub).toMatchObject({ index: 1, title: "Report", format: "markdown" });
    const text = decode(
      (await assets.read({ memoId: id, assetId: stub?.id ?? "" })) ?? new Uint8Array(),
    );
    expect(text).toContain("# Report");
    expect(text).toContain("This document is 1025 KB, too large to show here.");
    expect(text).toContain(`[Open in the Console](https://console.example/artifacts/${REF_2})`);
    expect(text).not.toContain("aaaa");
  });

  it("stores the could-not-be-loaded stub for an unknown id and logs the failure without content", async () => {
    const factory = fakeFactoryArtifacts();
    const { id, render, artifacts, assets } = setup(factory);
    const { lines } = await captureLogs(() => render(ref()));
    const [stub] = artifacts();
    expect(stub).toMatchObject({ index: 0, title: null, format: "markdown" });
    const text = decode(
      (await assets.read({ memoId: id, assetId: stub?.id ?? "" })) ?? new Uint8Array(),
    );
    expect(text).toContain("This document could not be loaded.");
    expect(text).toContain(`[Open in the Console](https://console.example/artifacts/${REF})`);
    expect(lines.find((l) => l["event"] === "reply.artifact_fetch_failed")).toMatchObject({
      memo_id: id,
      ref: REF,
      reason: "unavailable",
    });
  });

  it("treats a port that throws like an unreadable factory and never fails the reply", async () => {
    const factory: FactoryArtifacts = {
      read: async () => {
        throw new Error("down");
      },
      consoleUrl: (x) => `https://console.example/artifacts/${x}`,
    };
    const { render, artifacts } = setup(factory);
    const { lines } = await captureLogs(() => render([ref(), show(TABLE)].join("\n\n")));
    expect(artifacts().map((a) => a.kind)).toEqual(["show", "doc"]);
    expect(lines.find((l) => l["event"] === "reply.artifact_fetch_failed")).toMatchObject({
      ref: REF,
    });
  });

  it("enforces the cap itself when a port ignores maxBytes", async () => {
    const factory: FactoryArtifacts = {
      read: async () => html(MAX_FACTORY_DOC_BYTES + 5),
      consoleUrl: (x) => `https://console.example/artifacts/${x}`,
    };
    const { render, artifacts } = setup(factory);
    await render(ref());
    expect(artifacts()[0]).toMatchObject({ format: "markdown" });
    expect(artifacts()[0]?.bytes).toBeLessThan(1000);
  });

  const view = (title = "Where we stand") => ({
    title: "Standing",
    view: {
      title,
      blocks: [
        {
          block: "StatRow" as const,
          status: "ok" as const,
          bindings: [],
          stats: [{ label: "Alpha plan", value: 3 }],
        },
      ],
    },
  });

  it("stores a view as a show board of its figures, titled by the view", async () => {
    const factory = fakeFactoryArtifacts({ [REF]: view() });
    const { id, render, artifacts, assets } = setup(factory);
    await render(ref());
    const [board] = artifacts();
    expect(board).toMatchObject({ index: 0, kind: "show", title: "Where we stand" });
    expect(board?.format).toBeFalsy();
    const spec = JSON.parse(
      decode((await assets.read({ memoId: id, assetId: board?.id ?? "" })) ?? new Uint8Array()),
    );
    expect(ShowSpec.safeParse(spec).success).toBe(true);
    expect(spec.blocks.map((b: { type: string }) => b.type)).toEqual(["stat", "list"]);
    expect(spec.blocks[1].items[0].url).toBe(`https://console.example/artifacts/${REF}`);
  });

  it("stores the stub with the Console link for a view that cannot be shown and logs why", async () => {
    const huge = {
      block: "DataTable" as const,
      status: "ok" as const,
      bindings: [],
      columns: ["Plan"],
      rows: Array.from({ length: 200 }, () => ["x".repeat(400)]),
    };
    const factory = fakeFactoryArtifacts({
      [REF]: { title: "Standing", view: { title: "T", blocks: [huge] } },
    });
    const { id, render, artifacts, assets } = setup(factory);
    const { lines } = await captureLogs(() => render(ref()));
    const [stub] = artifacts();
    expect(stub).toMatchObject({ kind: "doc", format: "markdown", title: "T" });
    const text = decode(
      (await assets.read({ memoId: id, assetId: stub?.id ?? "" })) ?? new Uint8Array(),
    );
    expect(text).toContain("This view could not be shown here.");
    expect(text).toContain(`[Open in the Console](https://console.example/artifacts/${REF})`);
    expect(lines.find((l) => l["event"] === "reply.artifact_fetch_failed")).toMatchObject({
      ref: REF,
      reason: "too_large",
    });
  });

  it("stores the could-not-be-loaded stub for a view the factory cannot read", async () => {
    const { render, artifacts } = setup(fakeFactoryArtifacts());
    await render(ref());
    expect(artifacts()[0]).toMatchObject({ kind: "doc", format: "markdown", title: null });
  });

  it("leaves the fence a code block when no port is wired", async () => {
    const { id, render, artifacts } = setup();
    const { lines } = await captureLogs(() => render(ref()));
    expect(artifacts()).toEqual([]);
    expect(lines.find((l) => l["event"] === "reply.artifact_invalid")).toMatchObject({
      memo_id: id,
      kind: "doc",
      index: 0,
      reason: "unavailable",
    });
  });

  it("keeps both indexes in a reply with a typed fence and a ref fence", async () => {
    const factory = fakeFactoryArtifacts({ [REF]: html(100) });
    const { render, artifacts } = setup(factory);
    await render([fence("iris-doc title=Typed", "# typed"), ref(), show(TABLE)].join("\n\n"));
    expect(artifacts().map((a) => [a.kind, a.index, a.title, a.format])).toEqual([
      ["show", 0, null, null],
      ["doc", 0, "Typed", "markdown"],
      ["doc", 1, "Report", "html"],
    ]);
  });
});
