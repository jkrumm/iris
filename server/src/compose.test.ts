import { describe, expect, it } from "bun:test";
import { createSqliteDeviceStore } from "./adapters/sqlite-devices.js";
import { compose, type ComposeEnv } from "./compose.js";
import { PHONE_TOKEN } from "./http/test-support.js";
import { testStore } from "./memo/test-support.js";
import { fakeCombiner } from "./ports/fakes.js";

const DEVICE_TOKENS = `${PHONE_TOKEN}=iphone`;

function build(env: ComposeEnv) {
  const { clock, db } = testStore();
  const devices = createSqliteDeviceStore({ db, clock });
  const composed = compose({
    env,
    db,
    devices,
    clock,
    dataDir: "/nonexistent/iris-data",
    combiner: fakeCombiner(),
  });
  return { composed };
}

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
      "factory-chat",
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
      "agenda",
      "assets",
      "combiner",
      "destination",
      "diagrams",
      "factory",
      "factoryChat",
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
      FACTORY_CALLER_TOKEN: "factory-caller",
    });
    const { transcriber, destination, summarizer, speaker, factory, factoryChat, live } =
      composed.ports;
    for (const port of [
      transcriber,
      destination,
      summarizer,
      speaker,
      factory,
      factoryChat,
      live,
    ]) {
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
