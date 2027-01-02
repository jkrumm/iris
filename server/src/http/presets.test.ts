import { Database } from "bun:sqlite";
import { describe, expect, it } from "bun:test";
import { manualClock } from "basalt-server/test";
import { createSqlitePresetStore } from "../adapters/sqlite-presets.js";
import { createPresets, parsePresets, type ModelCatalog } from "../memo/presets.js";
import { fakeAudio, TEST_PRESETS_JSON, testPresets } from "../memo/test-support.js";
import { fakeDestination, fakeNotifier } from "../ports/fakes.js";
import { createStepHandlers } from "../pipeline/steps.js";
import { call, PHONE, testApp } from "./test-support.js";

type Json = Record<string, unknown>;
const id = () => crypto.randomUUID();
const STARTED = "2026-01-01T00:00:00.000Z";

describe("GET /v1/presets", () => {
  it("lists the presets with model and effort in the configured order, never the provider", async () => {
    const { app } = testApp({ presets: testPresets() });
    const res = await call(app, { path: "/v1/presets" });
    expect(res.status).toBe(200);
    const body = (await res.json()) as Json;
    expect(body["items"]).toEqual([
      {
        id: "standard",
        label: "Standard",
        detail: "Fast, for everyday memos",
        default: true,
        model: "small-model",
        modelName: "small-model",
        effort: "high",
      },
      {
        id: "smart",
        label: "Smart",
        detail: "A stronger model",
        default: false,
        model: "large-model",
        modelName: "large-model",
        effort: "medium",
      },
      {
        id: "thorough",
        label: "Thorough",
        detail: "The stronger model, thinking longer",
        default: false,
        model: "large-model",
        modelName: "large-model",
        effort: "high",
      },
    ]);
    expect(body["efforts"]).toEqual(["low", "medium", "high", "xhigh", "max"]);
    expect(body["models"]).toContainEqual({ id: "claude-sonnet-5-6", name: "Sonnet 5.6" });
    expect(JSON.stringify(body)).not.toContain("provider");
  });

  it("is an empty list when no presets are configured", async () => {
    const { app } = testApp();
    const res = await call(app, { path: "/v1/presets" });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ items: [] });
  });

  it("needs a device token", async () => {
    const { app } = testApp({ presets: testPresets() });
    expect((await call(app, { path: "/v1/presets", headers: {} })).status).toBe(401);
  });
});

describe("preset on a memo", () => {
  it("is taken by POST /memos and shown on the memo", async () => {
    const { app } = testApp({ presets: testPresets() });
    const res = await call(app, {
      method: "POST",
      path: "/v1/memos",
      json: { id: id(), mode: "auto", startedAt: STARTED, preset: "smart" },
    });
    expect(res.status).toBe(201);
    expect(((await res.json()) as Json)["preset"]).toBe("smart");
  });

  it("is taken by POST /memos/text", async () => {
    const { app } = testApp({ presets: testPresets() });
    const res = await call(app, {
      method: "POST",
      path: "/v1/memos/text",
      json: { id: id(), mode: "auto", startedAt: STARTED, text: "hi", preset: "thorough" },
    });
    expect(res.status).toBe(202);
    expect(((await res.json()) as Json)["preset"]).toBe("thorough");
  });

  it("runs an unknown id on the default instead of refusing it", async () => {
    const { app } = testApp({ presets: testPresets() });
    const res = await call(app, {
      method: "POST",
      path: "/v1/memos",
      json: { id: id(), mode: "auto", startedAt: STARTED, preset: "gone" },
    });
    expect(res.status).toBe(201);
    expect(((await res.json()) as Json)["preset"]).toBe("standard");
  });

  it("changes on complete while the take is recording", async () => {
    const { app } = testApp({ presets: testPresets() });
    const memoId = id();
    await call(app, {
      method: "POST",
      path: "/v1/memos",
      json: { id: memoId, mode: "auto", startedAt: STARTED, preset: "smart" },
    });
    await call(app, {
      method: "PUT",
      path: `/v1/memos/${memoId}/segments/0`,
      headers: { ...PHONE, "content-type": "audio/mp4" },
      body: new Uint8Array([1, 2, 3]),
    });
    const res = await call(app, {
      method: "POST",
      path: `/v1/memos/${memoId}/complete`,
      json: { segmentCount: 1, preset: "thorough" },
    });
    expect(res.status).toBe(202);
    expect(((await res.json()) as Json)["preset"]).toBe("thorough");
  });

  it("is omitted when no presets are configured", async () => {
    const { app } = testApp();
    const res = await call(app, {
      method: "POST",
      path: "/v1/memos",
      json: { id: id(), mode: "auto", startedAt: STARTED, preset: "smart" },
    });
    expect(res.status).toBe(201);
    expect(await res.json()).not.toHaveProperty("preset");
  });

  it("refuses an empty or oversized id as a bad request", async () => {
    const { app } = testApp({ presets: testPresets() });
    for (const preset of ["", "x".repeat(65)]) {
      const res = await call(app, {
        method: "POST",
        path: "/v1/memos",
        json: { id: id(), mode: "auto", startedAt: STARTED, preset },
      });
      expect(res.status).toBe(400);
    }
  });
});

describe("preset of a thread", () => {
  it("is the one the latest turn ran on, and the next turn keeps it", async () => {
    const destination = fakeDestination({ sessionPerMemo: true });
    const { app, store, runner } = testApp({
      presets: testPresets(),
      handlers: (s) => ({
        ...createStepHandlers({
          store: s,
          audio: fakeAudio(),
          destination,
          notifier: fakeNotifier(),
          presets: testPresets(),
        }),
      }),
    });
    const first = id();
    await call(app, {
      method: "POST",
      path: "/v1/memos/text",
      json: { id: first, mode: "auto", startedAt: STARTED, text: "one", preset: "thorough" },
    });
    await runner.idle();
    const thread = (await (await call(app, { path: `/v1/threads/${first}` })).json()) as {
      thread: Json;
    };
    expect(thread.thread["preset"]).toBe("thorough");

    const second = id();
    const res = await call(app, {
      method: "POST",
      path: "/v1/memos/text",
      json: { id: second, mode: "auto", startedAt: STARTED, text: "two", threadId: first },
    });
    expect(((await res.json()) as Json)["preset"]).toBe("thorough");
    await runner.idle();
    expect(destination.calls.map((c) => c.model?.effort)).toEqual(["high", "high"]);
    expect(destination.calls[1]).not.toHaveProperty("switchModel");
    expect(store.getThread(first)?.preset).toBe("thorough");
  });
});

describe("replacing the presets", () => {
  const ENTRIES = [
    { id: "standard", model: "claude-sonnet-5-6", effort: "low", default: true },
    { model: "claude-opus-5-6", effort: "xhigh" },
  ];
  /** The app over a stored preset list; `restart` reads the same database as a new process would. */
  function setup(options: { presetModels?: () => Promise<ModelCatalog> } = {}) {
    const db = new Database(":memory:");
    const restart = () =>
      createPresets(
        parsePresets(TEST_PRESETS_JSON) ?? [],
        createSqlitePresetStore({ db, clock: manualClock("2026-01-01T00:00:00.000Z") }),
      );
    const presets = restart();
    const destination = fakeDestination();
    const { app } = testApp({
      presets,
      ...options,
      handlers: (store) =>
        createStepHandlers({
          store,
          audio: fakeAudio(),
          destination,
          notifier: fakeNotifier(),
          presets,
        }),
    });
    const put = (items: unknown) =>
      call(app, { method: "PUT", path: "/v1/presets", json: { items } });
    const items = async () =>
      ((await (await call(app, { path: "/v1/presets" })).json()) as { items: Json[] }).items;
    return { app, restart, destination, put, items };
  }

  it("replaces the list, keeps the kept ids and applies to the next turn", async () => {
    const { app, destination, put, items } = setup();
    expect((await put(ENTRIES)).status).toBe(200);
    const [standard, added] = await items();
    expect(standard).toMatchObject({ id: "standard", modelName: "Sonnet 5.6", effort: "low" });
    expect(added).toMatchObject({ label: "Opus 5.6 · xhigh", modelName: "Opus 5.6" });

    await call(app, {
      method: "POST",
      path: "/v1/memos/text",
      json: { id: id(), mode: "auto", startedAt: STARTED, text: "hi", preset: added?.["id"] },
    });
    await Bun.sleep(20);
    expect(destination.calls[0]?.model).toEqual({
      provider: "gateway",
      model: "claude-opus-5-6",
      effort: "xhigh",
    });
  });

  it("locks the model again when the entry a conversation runs on is edited", async () => {
    const { app, destination, put } = setup();
    const send = (memoId: string, threadId?: string) =>
      call(app, {
        method: "POST",
        path: "/v1/memos/text",
        json: { id: memoId, mode: "auto", startedAt: STARTED, text: "hi", threadId },
      });
    await send(id());
    await Bun.sleep(20);
    await put(ENTRIES);
    await send(id(), "session-1");
    await Bun.sleep(20);
    expect(destination.calls[1]).toMatchObject({
      switchModel: true,
      model: { model: "claude-sonnet-5-6", effort: "low" },
    });
  });

  it("refuses a list that fails a check and changes nothing", async () => {
    const { put, items } = setup();
    const before = await items();
    const entry = { model: "claude-sonnet-5-6", effort: "low" };
    for (const list of [
      [entry],
      [{ ...entry, default: true }, entry, entry, entry, entry, entry],
      [{ ...entry, model: "claude-nothing-1", default: true }],
      [{ ...entry, id: "never-there", default: true }],
    ]) {
      expect((await put(list)).status).toBe(400);
    }
    expect(await items()).toEqual(before);
  });

  it("keeps the stored list over a restart and returns the configured one on reset", async () => {
    const { app, restart, put, items } = setup();
    await put(ENTRIES);
    expect(restart().list()).toEqual((await items()) as never);

    expect((await call(app, { method: "DELETE", path: "/v1/presets" })).status).toBe(200);
    expect((await items()).map((entry) => entry["id"])).toEqual(["standard", "smart", "thorough"]);
    expect(restart().list()).toEqual((await items()) as never);
  });

  it("names an unreadable model list, and refuses a replacement without it", async () => {
    const { app, put } = setup({ presetModels: () => Promise.reject(new Error("down")) });
    const res = await call(app, { path: "/v1/presets" });
    expect(await res.json()).toMatchObject({ modelsUnavailable: true });
    expect((await put(ENTRIES)).status).toBe(503);
  });

  it("needs a device token", async () => {
    const { app } = setup();
    for (const method of ["PUT", "DELETE"]) {
      const res = await call(app, { method, path: "/v1/presets", headers: {}, json: {} });
      expect(res.status).toBe(401);
    }
  });
});
