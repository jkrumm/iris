import { describe, expect, it } from "bun:test";
import { Elysia } from "elysia";
import { SpanKind, SpanStatusCode } from "basalt-server/telemetry";
import type { RecordedSpan } from "basalt-server/test";
import { recorded } from "../telemetry/test-support.js";
import { PHONE, testApp } from "./test-support.js";
import { requestTelemetry, statusOf } from "./request-telemetry.js";

async function spansOf(fn: () => Promise<unknown>) {
  const { spans } = await recorded(async () => {
    await fn();
    // `onAfterResponse` runs after the response is out.
    await new Promise((resolve) => setTimeout(resolve, 10));
  });
  return spans;
}

const attrs = (span: RecordedSpan | undefined) => span?.attributes;

// The span's own start and end, as the SDK clock reads them: [seconds, nanoseconds].
const durationMs = (span: RecordedSpan | undefined) =>
  span
    ? (span.endTime[0] - span.startTime[0]) * 1e3 + (span.endTime[1] - span.startTime[1]) / 1e6
    : Number.NaN;

const get = (
  app: ReturnType<typeof testApp>["app"],
  path: string,
  headers: Record<string, string> = PHONE,
) => app.handle(new Request(`http://localhost${path}`, { headers }));

describe("request telemetry", () => {
  it("records method, route template and status of a served route, never the path", async () => {
    const { app } = testApp();
    const spans = await spansOf(() => get(app, "/v1/memos/00000000-0000-4000-8000-000000000001"));
    const span = spans.find((s) => s.name.startsWith("GET /v1/memos"));
    expect(span?.name).toBe("GET /v1/memos/:id");
    expect(span?.kind).toBe(SpanKind.SERVER);
    expect(attrs(span)).toEqual({
      "http.request.method": "GET",
      "http.route": "/v1/memos/:id",
      "http.response.status_code": 404,
    });
    expect(span?.status.code).toBe(SpanStatusCode.OK);
    expect(JSON.stringify(spans)).not.toContain("00000000-0000-4000");
  });

  it("records an unauthenticated call as 401 and a route that does not exist as 404 unmatched", async () => {
    const { app } = testApp();
    const spans = await spansOf(async () => {
      await get(app, "/v1/whoami", {});
      await get(app, "/nope/a-secret-path", {});
    });
    expect(attrs(spans.find((s) => s.name === "GET /v1/whoami"))).toMatchObject({
      "http.response.status_code": 401,
    });
    const unmatched = spans.find((s) => s.name === "GET unmatched");
    expect(attrs(unmatched)).toMatchObject({
      "http.route": "unmatched",
      "http.response.status_code": 404,
    });
    expect(JSON.stringify(spans)).not.toContain("a-secret-path");
  });

  it("names the span of a request whose body fails to parse by its route", async () => {
    const { app } = testApp();
    const spans = await spansOf(async () => {
      await app.handle(
        new Request("http://localhost/v1/memos", {
          method: "POST",
          headers: { ...PHONE, "content-type": "application/json" },
          body: "{",
        }),
      );
      await app.handle(
        new Request("http://localhost/v1/memos", {
          method: "POST",
          headers: { ...PHONE, "content-type": "text/plain" },
          body: "x",
        }),
      );
    });
    expect(spans.map((s) => s.name)).toEqual(["POST /v1/memos", "POST /v1/memos"]);
  });

  it("records a 200", async () => {
    const { app } = testApp();
    const spans = await spansOf(() => get(app, "/health", {}));
    const health = spans.find((s) => s.name === "GET /health");
    expect(attrs(health)).toMatchObject({ "http.response.status_code": 200 });
  });

  it("measures from the request's arrival to the response", async () => {
    const app = new Elysia().use(requestTelemetry).get("/slow", async () => {
      await Bun.sleep(30);
      return "ok";
    });
    const spans = await spansOf(() => app.handle(new Request("http://localhost/slow")));
    expect(durationMs(spans.find((s) => s.name === "GET /slow"))).toBeGreaterThanOrEqual(25);
  });

  it("marks a 5xx as an errored span", async () => {
    const app = new Elysia().use(requestTelemetry).get("/boom", () => {
      throw new Error("kaboom");
    });
    const spans = await spansOf(() => app.handle(new Request("http://localhost/boom")));
    const span = spans.find((s) => s.name === "GET /boom");
    expect(attrs(span)).toMatchObject({ "http.response.status_code": 500 });
    expect(span?.status).toEqual({ code: SpanStatusCode.ERROR, message: "HTTP 500" });
  });
});

describe("statusOf", () => {
  it("reads the status a returned Response, a status() object or set.status carries", () => {
    expect(statusOf(new Response("x", { status: 206 }), 200)).toBe(206);
    expect(statusOf({ code: 409, response: "conflict" }, 200)).toBe(409);
    expect(statusOf("ok", 503)).toBe(503);
    expect(statusOf("ok", "Not Found")).toBe(404);
    expect(statusOf("ok", undefined)).toBe(200);
  });
});
