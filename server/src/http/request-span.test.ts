import { describe, expect, it } from "bun:test";
import { SpanKind, SpanStatusCode } from "basalt-server/telemetry";
import { Elysia } from "elysia";
import { requestSpan } from "basalt-server/elysia";
import { recorded } from "../telemetry/test-support.js";
import { call, PHONE, testApp } from "./test-support.js";

const MEMO_ID = "00000000-0000-4000-8000-000000000001";

describe("request span", () => {
  it("records method, route template and status of a served route, never the path", async () => {
    const { app } = testApp();
    const { spans, logs } = await recorded(() => call(app, { path: `/v1/memos/${MEMO_ID}` }));
    const span = spans.find((s) => s.name.startsWith("GET /v1/memos"));
    expect(span?.name).toBe("GET /v1/memos/:id");
    expect(span?.kind).toBe(SpanKind.SERVER);
    expect(span?.attributes).toMatchObject({
      "http.request.method": "GET",
      "http.route": "/v1/memos/:id",
      "http.response.status_code": 404,
    });
    expect(JSON.stringify([spans, logs])).not.toContain("00000000-0000-4000");
  });

  it("names a 401 by its route and a path no route matches by the method alone", async () => {
    const { app } = testApp();
    const { spans, logs } = await recorded(async () => {
      await call(app, { path: "/v1/whoami", headers: {} });
      await call(app, { path: "/nope/a-secret-path", headers: {} });
    });
    expect(spans.find((s) => s.name === "GET /v1/whoami")?.attributes).toMatchObject({
      "http.response.status_code": 401,
    });
    expect(spans.find((s) => s.name === "GET")?.attributes).toMatchObject({
      "http.response.status_code": 404,
    });
    expect(JSON.stringify([spans, logs])).not.toContain("a-secret-path");
  });

  it("names a malformed JSON body's span by its route and an unreadable content type's by the method", async () => {
    const { app } = testApp();
    const { spans } = await recorded(async () => {
      for (const [contentType, body] of [
        ["application/json", "{"],
        ["text/plain", "x"],
      ] as const) {
        await app.handle(
          new Request("http://localhost/v1/memos", {
            method: "POST",
            headers: { ...PHONE, "content-type": contentType },
            body,
          }),
        );
      }
    });
    // requestSpan names only a ParseError by its route; Elysia 2's bare 415 for a content type no parser reads stays "POST".
    expect(spans.map((s) => s.name)).toEqual(["POST /v1/memos", "POST"]);
  });

  it("marks a route that throws as an errored span with the error's class", async () => {
    const app = new Elysia().use(requestSpan()).get("/boom", () => {
      throw new Error("kaboom");
    });
    const { spans } = await recorded(() => app.handle(new Request("http://localhost/boom")));
    const span = spans.find((s) => s.name === "GET /boom");
    expect(span?.attributes).toMatchObject({
      "http.response.status_code": 500,
      "error.type": "Error",
    });
    expect(span?.status).toEqual({ code: SpanStatusCode.ERROR });
  });

  it("gives the sse.opened log of GET /v1/events the trace id of that request's span", async () => {
    const { app } = testApp({ sseKeepaliveMs: 1000 });
    const { spans, logs } = await recorded(async () => {
      const res = await call(app, { path: "/v1/events" });
      await res.body?.cancel();
    });
    const span = spans.find((s) => s.name === "GET /v1/events");
    const opened = logs.find((l) => l.body === "sse.opened");
    expect(span).toBeDefined();
    expect(opened?.traceId).toBe(span?.traceId);
    expect(opened?.spanId).toBe(span?.spanId);
  });

  it("leaves /health without a span", async () => {
    const { app } = testApp();
    const { spans } = await recorded(() => call(app, { path: "/health", headers: {} }));
    expect(spans.filter((s) => s.name.includes("/health"))).toEqual([]);
  });
});
