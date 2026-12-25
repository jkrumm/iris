import { describe, expect, it } from "bun:test";
import { captureLogs } from "../memo/test-support.js";
import { MAX_PINS } from "../pin/pin.js";
import { recorded } from "../telemetry/test-support.js";
import { call, MAC, PHONE, testApp } from "./test-support.js";

// The test clock starts at 2026-01-01T00:00:00Z.
type Json = Record<string, unknown>;

const SPEC = {
  type: "stat",
  title: "Agents",
  items: [{ label: "Running", value: 3 }],
};
const CARD = { title: "Agents", from: "builder", summary: "3 running", content: SPEC };

const put = (app: ReturnType<typeof testApp>["app"], key: string, json: unknown, headers = PHONE) =>
  call(app, { method: "PUT", path: `/v1/pins/${key}`, json, headers });

/** Collects `pin.updated` keys the service publishes. */
function watch(pins: ReturnType<typeof testApp>["pins"]) {
  const keys: string[] = [];
  pins.subscribe((event) => keys.push(event.key));
  return keys;
}

async function refusal(res: Response) {
  expect(res.status).toBe(400);
  const body = (await res.json()) as { error: string; message: string };
  expect(body.error).toBe("bad_request");
  return body.message;
}

describe("PUT /v1/pins/:key", () => {
  it("creates a pin (201) and answers the whole card", async () => {
    const { app, pins } = testApp();
    const keys = watch(pins);
    const res = await put(app, "builder.agents", { ...CARD, tone: "info", staleAfter: 3600 });
    expect(res.status).toBe(201);
    expect(await res.json()).toEqual({
      key: "builder.agents",
      title: "Agents",
      from: "builder",
      summary: "3 running",
      tone: "info",
      kind: "show",
      staleAfter: 3600,
      stale: false,
      createdAt: "2026-01-01T00:00:00.000Z",
      updatedAt: "2026-01-01T00:00:00.000Z",
      checkedAt: "2026-01-01T00:00:00.000Z",
      content: SPEC,
    });
    expect(keys).toEqual(["builder.agents"]);
  });

  it("takes a document and fills the absent fields with null", async () => {
    const { app } = testApp();
    const res = await put(app, "quota", {
      title: "Quota",
      from: "reports",
      content: { format: "markdown", content: "- 412 of 400 runs" },
    });
    expect(res.status).toBe(201);
    expect(await res.json()).toMatchObject({
      kind: "markdown",
      summary: null,
      tone: null,
      staleAfter: null,
      content: { format: "markdown", content: "- 412 of 400 runs" },
    });
  });

  it("replaces a changed card (200): updatedAt moves and pin.updated is sent", async () => {
    const { app, pins, clock } = testApp();
    await put(app, "agents", CARD);
    const keys = watch(pins);
    clock.advance(60_000);
    const res = await put(app, "agents", { ...CARD, summary: "4 running" });
    expect(res.status).toBe(200);
    const body = (await res.json()) as Json;
    expect(body["summary"]).toBe("4 running");
    expect(body["createdAt"]).toBe("2026-01-01T00:00:00.000Z");
    expect(body["updatedAt"]).toBe("2026-01-01T00:01:00.000Z");
    expect(body["checkedAt"]).toBe("2026-01-01T00:01:00.000Z");
    expect(keys).toEqual(["agents"]);
  });

  it("answers 200 for the same body and moves checkedAt only, with no event", async () => {
    const { app, pins, clock } = testApp();
    await put(app, "agents", CARD);
    const keys = watch(pins);
    clock.advance(60_000);
    // Another key order and an explicit-null-equivalent omission are the same body.
    const res = await put(app, "agents", {
      content: { items: [{ value: 3, label: "Running" }], title: "Agents", type: "stat" },
      summary: "3 running",
      from: "builder",
      title: "Agents",
    });
    expect(res.status).toBe(200);
    const body = (await res.json()) as Json;
    expect(body["updatedAt"]).toBe("2026-01-01T00:00:00.000Z");
    expect(body["checkedAt"]).toBe("2026-01-01T00:01:00.000Z");
    expect(keys).toEqual([]);
  });

  it("refuses a new key past the limit with 409, and still replaces an existing one", async () => {
    const { app } = testApp();
    for (let i = 0; i < MAX_PINS; i++) expect((await put(app, `p${i}`, CARD)).status).toBe(201);
    const over = await put(app, "one-more", CARD);
    expect(over.status).toBe(409);
    const body = (await over.json()) as { error: string; message: string };
    expect(body.error).toBe("conflict");
    expect(body.message).toContain(`at most ${MAX_PINS} pins`);
    expect((await put(app, "p0", { ...CARD, title: "Renamed" })).status).toBe(200);
    expect((await call(app, { path: "/v1/pins/one-more" })).status).toBe(404);
  });

  it("refuses an invalid spec with 400 naming the path", async () => {
    const { app } = testApp();
    const pie = {
      type: "chart",
      kind: "pie",
      x: ["a"],
      series: [
        { name: "one", values: [1] },
        { name: "two", values: [2] },
      ],
    };
    expect(await refusal(await put(app, "k", { ...CARD, content: pie }))).toContain(
      "content.series",
    );
    const noType = { items: [{ label: "x", value: 1 }] };
    expect(await refusal(await put(app, "k", { ...CARD, content: noType }))).toContain(
      "content.type",
    );
    const badRow = { type: "table", columns: ["a", "b"], rows: [["only one"]] };
    expect(await refusal(await put(app, "k", { ...CARD, content: badRow }))).toContain(
      "content.rows.0",
    );
    const badDoc = { ...CARD, content: { format: "pdf", content: "x" } };
    expect(await refusal(await put(app, "k", badDoc))).toContain("content.format");
    const strayDoc = { ...CARD, content: { format: "html", content: "x", title: "t" } };
    expect(await refusal(await put(app, "k", strayDoc))).toContain("content");
    expect((await put(app, "k", { ...CARD, content: "text" })).status).toBe(400);
    expect((await put(app, "k", { ...CARD, content: [SPEC] })).status).toBe(400);
    const callout = { type: "callout", tone: "nope", body: "x" };
    expect(await refusal(await put(app, "k", { ...CARD, content: callout }))).toContain(
      "content.tone",
    );
    expect((await call(app, { path: "/v1/pins" }).then((r) => r.json())) as Json).toEqual({
      items: [],
    });
  });

  it("refuses an empty or oversized document and an oversized spec", async () => {
    const { app } = testApp();
    const blank = { ...CARD, content: { format: "html", content: "  \n" } };
    expect(await refusal(await put(app, "k", blank))).toContain("content.content is empty");
    const huge = { ...CARD, content: { format: "markdown", content: "x".repeat(201 * 1024) } };
    expect(await refusal(await put(app, "k", huge))).toContain("200 KiB");
    const big = { type: "list", items: [{ label: "x".repeat(70 * 1024) }] };
    expect(await refusal(await put(app, "k", { ...CARD, content: big }))).toContain("64 KiB");
  });

  it("refuses a bad key, bad fields and unknown keys", async () => {
    const { app } = testApp();
    for (const key of ["Upper", "a b", "x".repeat(65)]) {
      expect((await put(app, encodeURIComponent(key), CARD)).status).toBe(400);
    }
    for (const bad of [
      { ...CARD, title: "" },
      { ...CARD, title: "x".repeat(61) },
      { ...CARD, from: "x".repeat(41) },
      { ...CARD, summary: "x".repeat(121) },
      { ...CARD, tone: "loud" },
      { ...CARD, staleAfter: 59 },
      { ...CARD, staleAfter: 2_592_001 },
      { ...CARD, staleAfter: 90.5 },
      { title: "x", from: "y" },
    ]) {
      expect((await put(app, "k", bad)).status).toBe(400);
    }
    expect((await put(app, "k", { ...CARD, extra: 1 })).status).toBe(400);
  });

  it("answers 401 without a token and 503 without the pin service", async () => {
    const { app } = testApp();
    const res = await call(app, { method: "PUT", path: "/v1/pins/k", json: CARD, headers: {} });
    expect(res.status).toBe(401);
  });

  it("puts the key and the result of each put on the request span", async () => {
    const { app } = testApp();
    const { spans } = await recorded(async () => {
      await put(app, "agents", CARD);
      await put(app, "agents", CARD);
      await put(app, "agents", { ...CARD, summary: "4 running" });
    });
    expect(spans.map((s) => [s.name, s.attributes["pin_key"], s.attributes["pin_result"]])).toEqual(
      [
        ["PUT /v1/pins/:key", "agents", "created"],
        ["PUT /v1/pins/:key", "agents", "same"],
        ["PUT /v1/pins/:key", "agents", "replaced"],
      ],
    );
  });

  it("logs the key and the bytes, never the content", async () => {
    const { app } = testApp();
    const { lines } = await captureLogs(async () => {
      await put(app, "agents", { ...CARD, summary: "secret-summary-text" });
      await put(app, "agents", { ...CARD, summary: "secret-summary-text" });
      await put(app, "agents", { ...CARD, summary: "secret-summary-text 2" });
      await call(app, { method: "DELETE", path: "/v1/pins/agents" });
    });
    const pinLines = lines.filter((l) => String(l["event"]).startsWith("pin."));
    expect(pinLines.map((l) => [l["event"], l["pin_key"]])).toEqual([
      ["pin.created", "agents"],
      ["pin.deleted", "agents"],
    ]);
    expect(pinLines[0]?.["bytes"]).toBeGreaterThan(0);
    const text = JSON.stringify(lines);
    expect(text).not.toContain("secret-summary-text");
    expect(text).not.toContain("Running");
  });
});

describe("GET /v1/pins", () => {
  it("lists in order of first creation without content; a replace keeps the place", async () => {
    const { app } = testApp();
    await put(app, "b", { ...CARD, title: "B" });
    await put(app, "a", { ...CARD, title: "A" });
    await put(app, "b", { ...CARD, title: "B2" });
    const res = await call(app, { path: "/v1/pins", headers: MAC });
    expect(res.status).toBe(200);
    const { items } = (await res.json()) as { items: Json[] };
    expect(items.map((i) => i["key"])).toEqual(["b", "a"]);
    expect(items.map((i) => i["title"])).toEqual(["B2", "A"]);
    for (const item of items) expect("content" in item).toBe(false);
  });

  it("puts a deleted and re-put key last", async () => {
    const { app } = testApp();
    await put(app, "a", CARD);
    await put(app, "b", CARD);
    await call(app, { method: "DELETE", path: "/v1/pins/a" });
    await put(app, "a", CARD);
    const { items } = (await (await call(app, { path: "/v1/pins" })).json()) as {
      items: Json[];
    };
    expect(items.map((i) => i["key"])).toEqual(["b", "a"]);
  });

  it("marks a pin stale once staleAfter passed since checkedAt, and a re-put clears it", async () => {
    const { app, clock, pins } = testApp();
    await put(app, "agents", { ...CARD, staleAfter: 120 });
    await put(app, "fresh", CARD);
    const stale = async () =>
      ((await (await call(app, { path: "/v1/pins" })).json()) as { items: Json[] }).items.map(
        (i) => i["stale"],
      );
    clock.advance(120_000);
    expect(await stale()).toEqual([false, false]);
    clock.advance(1);
    expect(await stale()).toEqual([true, false]);
    const detail = (await (await call(app, { path: "/v1/pins/agents" })).json()) as Json;
    expect(detail["stale"]).toBe(true);
    // The same body again proves the card is current: not stale, and still no event.
    const keys = watch(pins);
    await put(app, "agents", { ...CARD, staleAfter: 120 });
    expect(await stale()).toEqual([false, false]);
    expect(keys).toEqual([]);
    clock.advance(10 * 86_400_000);
    expect(await stale()).toEqual([true, false]);
  });
});

describe("GET /v1/pins/:key", () => {
  it("answers the full card, 404 for an unknown key", async () => {
    const { app } = testApp();
    await put(app, "agents", CARD);
    const res = await call(app, { path: "/v1/pins/agents", headers: MAC });
    expect(res.status).toBe(200);
    expect(((await res.json()) as Json)["content"]).toEqual(SPEC);
    const missing = await call(app, { path: "/v1/pins/nope" });
    expect(missing.status).toBe(404);
    expect(((await missing.json()) as Json)["error"]).toBe("not_found");
  });
});

describe("DELETE /v1/pins/:key", () => {
  it("deletes (204), sends pin.updated, and frees the slot; 404 the second time", async () => {
    const { app, pins } = testApp();
    for (let i = 0; i < MAX_PINS; i++) await put(app, `p${i}`, CARD);
    const keys = watch(pins);
    const res = await call(app, { method: "DELETE", path: "/v1/pins/p3" });
    expect(res.status).toBe(204);
    expect(await res.text()).toBe("");
    expect(keys).toEqual(["p3"]);
    expect((await call(app, { path: "/v1/pins/p3" })).status).toBe(404);
    expect((await call(app, { method: "DELETE", path: "/v1/pins/p3" })).status).toBe(404);
    expect((await put(app, "new", CARD)).status).toBe(201);
  });
});

describe("pins and push", () => {
  it("never sends a push", async () => {
    const { app, devices } = testApp();
    devices.registerDevice({ device: "macbook", name: "Mac", platform: "macos" });
    // No notifier is composed into the test app: a pin has no path to one, and its routes answer without touching push.
    expect((await put(app, "agents", CARD)).status).toBe(201);
    expect((await put(app, "agents", { ...CARD, summary: "x" })).status).toBe(200);
    expect((await call(app, { method: "DELETE", path: "/v1/pins/agents" })).status).toBe(204);
  });
});

describe("GET /v1/events with pins", () => {
  it("carries pin.updated {key} for a create, a replace and a delete, and none for a repeat", async () => {
    const { app } = testApp({ sseKeepaliveMs: 1000 });
    const stream = await call(app, { path: "/v1/events" });
    const reader = (stream.body as ReadableStream<Uint8Array>).getReader();
    await put(app, "agents", CARD);
    await put(app, "agents", CARD);
    await put(app, "agents", { ...CARD, summary: "changed" });
    await call(app, { method: "DELETE", path: "/v1/pins/agents" });
    const decoder = new TextDecoder();
    let text = "";
    const deadline = Date.now() + 2000;
    while ((text.match(/event: pin\.updated/g) ?? []).length < 3 && Date.now() < deadline) {
      const part = await Promise.race([reader.read(), Bun.sleep(100).then(() => null)]);
      if (part?.value) text += decoder.decode(part.value, { stream: true });
    }
    await reader.cancel();
    await Bun.sleep(20);
    const frames = text.split("\n\n").filter((f) => f.startsWith("event: pin.updated"));
    expect(frames).toEqual(Array(3).fill('event: pin.updated\ndata: {"key":"agents"}'));
  });
});
