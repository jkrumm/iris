import { afterEach, describe, expect, it } from "bun:test";
import { until } from "basalt-server/test";
import { createTelemetryRelay } from "../telemetry/relay.js";
import { createOtlpForwarder, MAX_IN_FLIGHT } from "./otlp-forwarder.js";

// The sender posts with the platform's fetch, which takes no injected double: each test posts to a loopback server it owns.
const servers: Array<{ stop(force?: boolean): unknown }> = [];
afterEach(() => {
  for (const server of servers.splice(0)) void server.stop(true);
});

function collector(handler: (request: Request) => Response | Promise<Response>) {
  const server = Bun.serve({ port: 0, hostname: "127.0.0.1", fetch: handler });
  servers.push(server);
  return `http://127.0.0.1:${server.port}`;
}

describe("createOtlpForwarder", () => {
  it("posts the payload as JSON to the signal's path with the configured headers", async () => {
    const received: Array<{ path: string; headers: Headers; body: string }> = [];
    const base = collector(async (request) => {
      received.push({
        path: new URL(request.url).pathname,
        headers: request.headers,
        body: await request.text(),
      });
      return new Response("{}");
    });
    const forwarder = createOtlpForwarder({
      endpoint: `${base}/`,
      headers: { authorization: "key", "content-type": "text/plain" },
    });
    await forwarder.send("logs", { a: 1 });
    expect(received).toHaveLength(1);
    expect(received[0]?.path).toBe("/v1/logs");
    expect(received[0]?.headers.get("authorization")).toBe("key");
    expect(received[0]?.headers.get("content-type")).toBe("application/json");
    expect(received[0]?.body).toBe('{"a":1}');
  });

  it("resolves without an endpoint", async () => {
    const forwarder = createOtlpForwarder({ endpoint: undefined });
    await expect(forwarder.send("traces", {})).resolves.toBeUndefined();
  });

  it("rejects when the collector refuses the batch or is unreachable", async () => {
    const refused = createOtlpForwarder({
      endpoint: collector(() => new Response("no", { status: 503 })),
    });
    await expect(refused.send("traces", {})).rejects.toThrow("traces batch: 503");
    const closed = Bun.serve({ port: 0, hostname: "127.0.0.1", fetch: () => new Response("") });
    const down = createOtlpForwarder({ endpoint: `http://127.0.0.1:${closed.port}` });
    await closed.stop(true);
    await expect(down.send("traces", {})).rejects.toThrow("unreachable");
  });

  it("carries the sender's cause in the rejection when the collector is unreachable", async () => {
    const closed = Bun.serve({ port: 0, hostname: "127.0.0.1", fetch: () => new Response("") });
    const port = closed.port;
    await closed.stop(true);
    const lines: Array<{ event: string; fields: Record<string, unknown> }> = [];
    const relay = createTelemetryRelay({
      nodeEnv: "development",
      exporter: createOtlpForwarder({ endpoint: `http://127.0.0.1:${port}` }),
      log: (event, fields) => lines.push({ event, fields }),
    });
    relay.relay(
      {
        resource: { serviceName: "iris-macos", deviceName: "mac", appVersion: "dev" },
        spans: [],
        logs: [
          {
            timestamp: "2026-12-04T00:00:00.000Z",
            severity: "info",
            body: "relay probe",
            attributes: {},
          },
        ],
        dropped: 0,
      },
      "macbook",
    );
    await relay.idle();
    const failed = lines.filter((line) => line.event === "telemetry.relay_failed");
    expect(failed).toHaveLength(1);
    expect(failed[0]?.fields["error"]).toMatch(/^logs export failed: unreachable: \S/);
  });

  it("rejects without a request once the cap is outstanding, and recovers when they settle", async () => {
    const held: Array<(response: Response) => void> = [];
    const forwarder = createOtlpForwarder({
      endpoint: collector(() => new Promise<Response>((resolve) => held.push(resolve))),
    });
    const posts = Array.from({ length: MAX_IN_FLIGHT }, () => forwarder.send("traces", {}));
    await expect(forwarder.send("traces", {})).rejects.toThrow("posts already in flight");
    await until(() => held.length === MAX_IN_FLIGHT, "the in-flight posts reach the collector");
    for (const resolve of held) resolve(new Response("{}"));
    await Promise.all(posts);
    const after = forwarder.send("traces", {});
    await until(() => held.length === MAX_IN_FLIGHT + 1, "the next post reaches the collector");
    held.at(-1)?.(new Response("{}"));
    await after;
  });
});
