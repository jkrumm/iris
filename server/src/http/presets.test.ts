import { describe, expect, it } from "bun:test";
import { fakeAudio, testPresets } from "../memo/test-support.js";
import { fakeDestination, fakeNotifier } from "../ports/fakes.js";
import { createStepHandlers } from "../pipeline/steps.js";
import { call, PHONE, testApp } from "./test-support.js";

type Json = Record<string, unknown>;
const id = () => crypto.randomUUID();
const STARTED = "2026-01-01T00:00:00.000Z";

describe("GET /v1/presets", () => {
  it("lists id, label, detail and default in the configured order, never provider or model", async () => {
    const { app } = testApp({ presets: testPresets() });
    const res = await call(app, { path: "/v1/presets" });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      items: [
        { id: "standard", label: "Standard", detail: "Fast, for everyday memos", default: true },
        { id: "smart", label: "Smart", detail: "A stronger model", default: false },
        {
          id: "thorough",
          label: "Thorough",
          detail: "The stronger model, thinking longer",
          default: false,
        },
      ],
    });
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
