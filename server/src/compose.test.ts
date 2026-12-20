import { describe, expect, it } from "bun:test";
import { createSqliteDeviceStore } from "./adapters/sqlite-devices.js";
import { createApp } from "./app.js";
import { compose, type ComposeEnv } from "./compose.js";
import { call, PHONE, PHONE_TOKEN } from "./http/test-support.js";
import { createMemoEvents } from "./memo/events.js";
import { createMemoMedia } from "./memo/media.js";
import { createRunner } from "./memo/runner.js";
import { createMemoService } from "./memo/service.js";
import { fakeAudio, testStore } from "./memo/test-support.js";
import { createStepHandlers } from "./pipeline/steps.js";
import { fakeCombiner, type fakeNotifier } from "./ports/fakes.js";

const DEVICE_TOKENS = `${PHONE_TOKEN}=iphone`;

function build(env: ComposeEnv, combiner = fakeCombiner()) {
  const { store, clock, db } = testStore();
  const devices = createSqliteDeviceStore({ db, clock });
  const composed = compose({
    env,
    db,
    devices,
    clock,
    dataDir: "/nonexistent/iris-data",
    combiner,
  });
  return { composed, store, clock, db, devices };
}

function fakesApp() {
  const { composed, store, clock, devices } = build({
    IRIS_FAKES: true,
    IRIS_DEVICE_TOKENS: DEVICE_TOKENS,
  });
  const fakes = {
    ...composed.ports,
    notifier: composed.notifier as ReturnType<typeof fakeNotifier>,
  };
  const events = createMemoEvents();
  const audio = fakeAudio();
  const handlers = createStepHandlers({
    store,
    audio,
    transcriber: fakes.transcriber,
    destination: fakes.destination,
    summarizer: fakes.summarizer,
    notifier: fakes.notifier,
  });
  const runner = createRunner({ store, handlers, events, clock });
  const memos = createMemoService({
    store,
    runner,
    events,
    audio,
    clock,
    maxSegmentBytes: 1024,
    hermes: true,
  });
  const media = createMemoMedia({
    store,
    audio,
    combiner: fakes.combiner,
    speaker: fakes.speaker,
    speechCache: fakes.speechCache,
    assets: fakes.assets,
  });
  const app = createApp({
    deviceTokens: composed.deviceTokens,
    degraded: ["fakes"],
    memos,
    stats: composed.stats,
    devices,
    media,
  });
  return { app, fakes };
}

describe("compose with IRIS_FAKES", () => {
  it("drives a memo to notified and answers every R1 endpoint", async () => {
    const { app, fakes } = fakesApp();
    const id = crypto.randomUUID();

    const health = await call(app, { path: "/health", headers: {} });
    expect(await health.json()).toMatchObject({ status: "degraded", degraded: ["fakes"] });

    await call(app, {
      method: "POST",
      path: "/v1/memos",
      json: { id, mode: "auto", startedAt: "2026-01-01T00:00:00.000Z" },
    });
    await call(app, {
      method: "PUT",
      path: `/v1/memos/${id}/segments/0`,
      headers: { ...PHONE, "content-type": "audio/mp4" },
      body: new Uint8Array(8).fill(3),
    });
    await call(app, {
      method: "POST",
      path: `/v1/memos/${id}/complete`,
      json: { segmentCount: 1 },
    });

    const result = await call(app, { path: `/v1/memos/${id}/result?wait=5` });
    expect(result.status).toBe(200);
    expect(await result.json()).toMatchObject({ id, state: "notified" });
    expect(fakes.notifier.calls).toHaveLength(1);

    const audio = await call(app, {
      path: `/v1/memos/${id}/audio`,
      headers: { ...PHONE, range: "bytes=0-9" },
    });
    expect(audio.status).toBe(206);

    const speech = await call(app, { path: `/v1/memos/${id}/speech` });
    expect(speech.headers.get("content-type")).toContain("audio/mpeg");
    expect(new Uint8Array(await speech.arrayBuffer()).slice(0, 2)).toEqual(
      new Uint8Array([0xff, 0xfb]),
    );

    const detail = await call(app, { path: `/v1/memos/${id}` });
    expect(await detail.json()).toMatchObject({
      kind: "note",
      actions: ["fake_search", "fake_write"],
      summary: { headline: "Notiz", detail: "Details", spoken: "Gesprochen." },
    });

    expect((await call(app, { path: "/v1/herd" })).status).toBe(404);

    // The stats store comes from compose(), over the same database as the memo store.
    const stats = await call(app, { path: "/v1/stats" });
    expect(stats.status).toBe(200);
    expect(((await stats.json()) as { perDay: { count: number }[] }).perDay[0]?.count).toBe(1);

    const register = await call(app, {
      method: "POST",
      path: "/v1/devices/register",
      json: { name: "Test Phone", platform: "ios" },
    });
    expect(register.status).toBe(200);
  });
});

describe("compose", () => {
  it("fakes mode builds every port, ignores downstream env and lists only fakes", () => {
    const { composed } = build({
      IRIS_FAKES: true,
      IRIS_DEVICE_TOKENS: DEVICE_TOKENS,
      OTEL_EXPORTER_OTLP_ENDPOINT: "http://127.0.0.1:4318",
      AUDIO_DOOR_URL: "http://127.0.0.1:1/v1",
      AUDIO_DOOR_TOKEN: "door-token",
    });
    const { transcriber, destination, summarizer, speaker } = composed.ports;
    for (const port of [transcriber, destination, summarizer, speaker]) {
      expect(port).toBeDefined();
    }
    expect(composed.degraded).toEqual(["fakes"]);
    expect(composed.notifierKind).toBe("fakes");
    expect(composed.closeTransport).toBeUndefined();
  });

  it("an empty env builds no downstream and reports each missing one in order", () => {
    const { composed } = build({});
    const { transcriber, destination, summarizer, speaker } = composed.ports;
    for (const port of [transcriber, destination, summarizer, speaker]) {
      expect(port).toBeUndefined();
    }
    expect(composed.degraded).toEqual([
      "otel",
      "device-tokens",
      "transcribe",
      "act",
      "calls",
      "summarize",
      "speech",
      "factory",
    ]);
    expect(composed.notifierKind).toBe("log");
    expect(composed.deviceTokens).toEqual([]);
  });

  it("composes no routing port: no herd, decider or other destination", () => {
    const { composed } = build({
      IRIS_FAKES: true,
      HERMES_URL: "http://127.0.0.1:1",
      HERMES_TOKEN: "t",
    });
    expect(Object.keys(composed.ports).toSorted()).toEqual([
      "assets",
      "combiner",
      "destination",
      "diagrams",
      "factory",
      "imageNormalizer",
      "imageStore",
      "live",
      "speaker",
      "speechCache",
      "summarizer",
      "transcriber",
    ]);
  });

  it("env URLs build the real adapters without touching the network", () => {
    const { composed } = build({
      OTEL_EXPORTER_OTLP_ENDPOINT: "http://127.0.0.1:1",
      IRIS_DEVICE_TOKENS: DEVICE_TOKENS,
      AUDIO_DOOR_URL: "http://127.0.0.1:1/v1",
      AUDIO_DOOR_TOKEN: "door-token",
      AGW_URL: "http://127.0.0.1:1",
      AGW_API_SECRET: "agw-secret",
      HERMES_URL: "http://127.0.0.1:1",
      HERMES_TOKEN: "token",
      FACTORY_URL: "http://127.0.0.1:1",
      FACTORY_READ_TOKEN: "factory-read",
      FACTORY_CONSOLE_URL: "https://console.example.com",
    });
    const { transcriber, destination, summarizer, speaker, factory, live } = composed.ports;
    for (const port of [transcriber, destination, summarizer, speaker, factory, live]) {
      expect(port).toBeDefined();
    }
    expect(composed.degraded).toEqual([]);
    expect(composed.notifierKind).toBe("log");
  });

  it("the audio door needs both its URL and its token, else transcribe, speech and calls are degraded", () => {
    const url = "http://127.0.0.1:1/v1";
    for (const env of [{ AUDIO_DOOR_URL: url }, { AUDIO_DOOR_TOKEN: "t" }]) {
      const { ports, degraded } = build(env).composed;
      expect([ports.transcriber, ports.speaker, ports.live]).toEqual([
        undefined,
        undefined,
        undefined,
      ]);
      expect(degraded).toContain("transcribe");
      expect(degraded).toContain("speech");
      expect(degraded).toContain("calls");
    }
    const both = build({ AUDIO_DOOR_URL: url, AUDIO_DOOR_TOKEN: "t" }).composed;
    expect(both.ports.transcriber).toBeDefined();
    expect(both.ports.speaker).toBeDefined();
    expect(both.ports.live).toBeDefined();
    expect(both.degraded).not.toContain("transcribe");
    expect(both.degraded).not.toContain("speech");
    expect(both.degraded).not.toContain("calls");
  });

  it("the agent-workflows host needs both its URL and its secret, else summarize is degraded", () => {
    const url = "http://127.0.0.1:1";
    for (const env of [{ AGW_URL: url }, { AGW_API_SECRET: "s" }]) {
      const { ports, degraded } = build(env).composed;
      expect(ports.summarizer).toBeUndefined();
      expect(degraded).toContain("summarize");
    }
    const both = build({ AGW_URL: url, AGW_API_SECRET: "s" }).composed;
    expect(both.ports.summarizer).toBeDefined();
    expect(both.degraded).not.toContain("summarize");
  });

  it("Hermes is the single destination and needs both its URL and token, else act is degraded", () => {
    for (const env of [{ HERMES_URL: "http://127.0.0.1:1" }, { HERMES_TOKEN: "t" }]) {
      const { composed } = build(env);
      expect(composed.ports.destination).toBeUndefined();
      expect(composed.degraded).toContain("act");
    }
    const { composed } = build({ HERMES_URL: "http://127.0.0.1:1", HERMES_TOKEN: "t" });
    expect(composed.ports.destination).toBeDefined();
    expect(composed.degraded).not.toContain("act");
  });

  it("the factory read needs its URL, its token and the Console's base, else factory is degraded", () => {
    const all = {
      FACTORY_URL: "http://127.0.0.1:1",
      FACTORY_READ_TOKEN: "t",
      FACTORY_CONSOLE_URL: "https://console.example.com",
    };
    for (const missing of Object.keys(all) as (keyof typeof all)[]) {
      const { [missing]: _, ...partial } = all;
      const { composed } = build(partial);
      expect(composed.ports.factory).toBeUndefined();
      expect(composed.degraded).toContain("factory");
    }
    const { composed } = build(all);
    expect(composed.ports.factory?.consoleUrl("artifact_x")).toBe(
      "https://console.example.com/artifacts/artifact_x",
    );
    expect(composed.degraded).not.toContain("factory");
  });

  it("fakes mode lists only its own degraded entries", () => {
    expect(build({ IRIS_FAKES: true }).composed.degraded).toEqual([
      "otel",
      "fakes",
      "device-tokens",
    ]);
  });
});
