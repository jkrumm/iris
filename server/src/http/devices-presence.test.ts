import { describe, expect, it } from "bun:test";
import { call, MAC, PHONE, testApp } from "./test-support.js";

const put = (
  app: ReturnType<typeof testApp>["app"],
  json: unknown,
  headers: Record<string, string> = MAC,
) => call(app, { method: "PUT", path: "/v1/devices/presence", json, headers });

const inMinutes = (t: ReturnType<typeof testApp>, minutes: number) =>
  new Date(t.clock.now().getTime() + minutes * 60_000).toISOString();

describe("PUT /v1/devices/presence", () => {
  it("marks a registered Mac active until the reported time", async () => {
    const t = testApp();
    t.devices.registerDevice({ device: "macbook", name: "Mac", platform: "macos" });
    const res = await put(t.app, { activeUntil: inMinutes(t, 2) });
    expect(res.status).toBe(204);
    expect(t.presence.activeDevices()).toEqual(["macbook"]);
    t.clock.advance(2 * 60_000);
    expect(t.presence.activeDevices()).toEqual([]);
  });

  it("counts at most five minutes of a time far ahead", async () => {
    const t = testApp();
    t.devices.registerDevice({ device: "macbook", name: "Mac", platform: "macos" });
    await put(t.app, { activeUntil: inMinutes(t, 600) });
    t.clock.advance(5 * 60_000);
    expect(t.presence.activeDevices()).toEqual([]);
  });

  it("clears on null", async () => {
    const t = testApp();
    t.devices.registerDevice({ device: "macbook", name: "Mac", platform: "macos" });
    await put(t.app, { activeUntil: inMinutes(t, 2) });
    expect((await put(t.app, { activeUntil: null })).status).toBe(204);
    expect(t.presence.activeDevices()).toEqual([]);
  });

  it("is 400 for a device that is not a registered Mac", async () => {
    const t = testApp();
    expect((await put(t.app, { activeUntil: inMinutes(t, 2) })).status).toBe(400);
    t.devices.registerDevice({ device: "iphone", name: "iPhone", platform: "ios" });
    expect((await put(t.app, { activeUntil: inMinutes(t, 2) }, PHONE)).status).toBe(400);
    expect(t.presence.activeDevices()).toEqual([]);
  });

  it("is 400 for a body that is not a time, and 401 without a token", async () => {
    const t = testApp();
    t.devices.registerDevice({ device: "macbook", name: "Mac", platform: "macos" });
    expect((await put(t.app, { activeUntil: "tomorrow" })).status).toBe(400);
    expect((await put(t.app, { activeUntil: "2026-13-45T99:00:00Z" })).status).toBe(400);
    expect((await put(t.app, {})).status).toBe(400);
    expect((await put(t.app, { activeUntil: null }, {})).status).toBe(401);
  });
});
