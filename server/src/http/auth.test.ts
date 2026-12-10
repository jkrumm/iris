import { createHealth } from "basalt-server/lifecycle";
import { describe, expect, it } from "bun:test";
import { createApp } from "../app.js";
import { deviceForToken, parseDeviceTokens } from "./auth.js";
import { MAC_TOKEN, PHONE_TOKEN, testApp, TOKENS } from "./test-support.js";

const tokens = parseDeviceTokens(TOKENS);
const { memos, app } = testApp();
const get = (path: string, auth?: string) =>
  app.handle(
    new Request(`http://iris.test${path}`, auth ? { headers: { authorization: auth } } : {}),
  );

describe("parseDeviceTokens", () => {
  it("parses trimmed pairs and skips blank ones", () => {
    const parsed = parseDeviceTokens(` ${PHONE_TOKEN} = iphone ,, ${MAC_TOKEN}=macbook,`);
    expect(parsed.map((token) => token.name)).toEqual(["iphone", "macbook"]);
  });

  it("returns no tokens for an empty string", () => {
    expect(parseDeviceTokens("")).toEqual([]);
  });

  it("throws on a malformed entry with its position and no value", () => {
    const malformed = [
      MAC_TOKEN,
      "short=macbook",
      `${MAC_TOKEN} x=macbook`,
      `=macbook`,
      `${MAC_TOKEN}=`,
      `${MAC_TOKEN}=mac book`,
      `${MAC_TOKEN}=macbook:${MAC_TOKEN}`,
      `${MAC_TOKEN}=iphone`,
    ];
    for (const entry of malformed) {
      let message = "";
      try {
        parseDeviceTokens(`${PHONE_TOKEN}=iphone,${entry}`);
      } catch (error) {
        message = String(error);
      }
      expect(message).toStartWith("Error: IRIS_DEVICE_TOKENS entry 2");
      expect(message).not.toContain(MAC_TOKEN);
      expect(message).not.toContain("short");
    }
  });
});

describe("deviceForToken", () => {
  it("resolves known tokens and rejects unknown ones of any length", () => {
    expect(deviceForToken(tokens, MAC_TOKEN)).toBe("macbook");
    expect(deviceForToken(tokens, `${MAC_TOKEN}-and-more`)).toBeNull();
    expect(deviceForToken(tokens, "")).toBeNull();
  });
});

describe("/v1 guard", () => {
  it("401s without a token", async () => {
    expect((await get("/v1/whoami")).status).toBe(401);
  });

  it("401s with a wrong token or wrong scheme", async () => {
    expect((await get("/v1/whoami", "Bearer nope")).status).toBe(401);
    expect((await get("/v1/whoami", `Basic ${PHONE_TOKEN}`)).status).toBe(401);
  });

  it("401s everything when no tokens are configured", async () => {
    const open = createApp({ deviceTokens: [], memos });
    const res = await open.handle(
      new Request("http://iris.test/v1/whoami", { headers: { authorization: "Bearer " } }),
    );
    expect(res.status).toBe(401);
  });

  it("passes a valid token and names the device", async () => {
    const res = await get("/v1/whoami", `Bearer ${PHONE_TOKEN}`);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ device: "iphone" });
  });

  it("401s a wrong token whatever the body, never 400 or 422", async () => {
    const id = "6f1c1f2e-1b1a-4c3a-9d0e-0a1b2c3d4e5f";
    const bodies = [
      // schema-invalid, unparseable, and refused by the route's own parser (PATCH)
      { method: "POST", path: "/v1/memos", body: '{"id":1}', type: "application/json" },
      { method: "POST", path: "/v1/memos", body: "{not json", type: "application/json" },
      { method: "POST", path: "/v1/memos", body: "x", type: "multipart/form-data; boundary=b" },
      { method: "POST", path: "/v1/devices/register", body: "{}", type: "application/json" },
      { method: "PATCH", path: `/v1/memos/${id}`, body: '{"dnoe":true}', type: "application/json" },
      { method: "PATCH", path: `/v1/memos/${id}`, body: "{not json", type: "application/json" },
    ];
    for (const { method, path, body, type } of bodies) {
      const headers = { authorization: "Bearer nope", "content-type": type };
      const res = await app.handle(
        new Request(`http://iris.test${path}`, { method, body, headers }),
      );
      expect([method, path, body, res.status, await res.text()]).toEqual([
        method,
        path,
        body,
        401,
        "Unauthorized",
      ]);
    }
  });

  it("401s a wrong token before query validation", async () => {
    expect((await get("/v1/stats?days=abc", "Bearer nope")).status).toBe(401);
  });

  it("leaves /health public", async () => {
    const res = await get("/health");
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({
      status: "ok",
      version: "unknown",
      reasons: [],
      degraded: [],
      inflight: 0,
    });
  });

  it("reports degraded subsystems on /health", async () => {
    const degraded = createApp({ deviceTokens: tokens, memos, degraded: ["otel"] });
    const res = await degraded.handle(new Request("http://iris.test/health"));
    expect(await res.json()).toMatchObject({
      status: "degraded",
      reasons: ["otel"],
      degraded: ["otel"],
    });
  });

  it("answers the lifecycle's version, and 503 once it drains", async () => {
    const health = createHealth("abc1234");
    const app = createApp({ deviceTokens: tokens, memos, health });
    health.drain();
    const res = await app.handle(new Request("http://iris.test/health"));
    expect(res.status).toBe(503);
    expect(await res.json()).toMatchObject({ status: "draining", version: "abc1234" });
  });

  it("reports the in-flight memo count on /health", async () => {
    const busy = createApp({ deviceTokens: tokens, memos, inflight: () => 2 });
    const res = await busy.handle(new Request("http://iris.test/health"));
    expect(await res.json()).toMatchObject({ status: "ok", inflight: 2 });
  });
});
