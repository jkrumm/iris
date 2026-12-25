import { describe, expect, it } from "bun:test";
import { sampleAsk } from "../ask/test-support.js";
import { testStore } from "../memo/test-support.js";
import { fixedClock } from "../ports/clock.js";
import { fakeApnsTransport } from "../ports/fakes.js";
import { createApnsNotifier } from "./notifier-apns.js";
import { createSqliteDeviceStore } from "./sqlite-devices.js";

const TOPIC = "com.example.iris";

function setup() {
  const { db, clock } = testStore();
  const devices = createSqliteDeviceStore({ db, clock });
  devices.registerDevice({
    device: "iphone",
    name: "iPhone",
    platform: "ios",
    apnsEnv: "production",
    apnsToken: "aa11",
  });
  devices.registerDevice({
    device: "mac",
    name: "Mac",
    platform: "macos",
    apnsEnv: "production",
    apnsToken: "cc33",
  });
  devices.registerDevice({
    device: "tokenless",
    name: "Old iPad",
    platform: "ios",
    apnsEnv: "production",
  });
  const transport = fakeApnsTransport();
  const notifier = createApnsNotifier({
    transport,
    devices,
    topic: TOPIC,
    clock: fixedClock("2026-01-01T12:00:00.000Z"),
    logger: () => {},
  });
  return { notifier, transport, devices };
}

describe("ask pushes to APNs", () => {
  it("alerts every device that has a token, and no other, on the ask's collapse id", async () => {
    const { notifier, transport } = setup();
    const ask = sampleAsk({ id: "ask-42" });
    expect(await notifier.askAlert({ ask, badge: 1, reminder: false })).toEqual({ delivered: 2 });
    expect(
      transport.calls.map((c) => [c.deviceToken, c.headers.pushType, c.headers.collapseId]),
    ).toEqual([
      ["aa11", "alert", "ask-42"],
      ["cc33", "alert", "ask-42"],
    ]);
  });

  it("alerts a phone registered under a second name once", async () => {
    const { notifier, transport, devices } = setup();
    devices.registerDevice({
      device: "iphone-2",
      name: "iPhone",
      platform: "ios",
      apnsToken: "aa11",
    });
    const ask = sampleAsk({ id: "ask-42" });
    expect(await notifier.askAlert({ ask, badge: 1, reminder: false })).toEqual({ delivered: 2 });
    expect(transport.calls.map((c) => c.deviceToken).sort()).toEqual(["aa11", "cc33"]);
  });

  it("sends the reminder as the same alert", async () => {
    const { notifier, transport } = setup();
    const ask = sampleAsk({ id: "ask-42" });
    expect(await notifier.askAlert({ ask, badge: 1, reminder: true })).toEqual({ delivered: 2 });
    expect(transport.calls.map((c) => c.payload)).toEqual([
      expect.objectContaining({ ask: expect.objectContaining({ id: "ask-42" }) }),
      expect.objectContaining({ ask: expect.objectContaining({ id: "ask-42" }) }),
    ]);
  });

  it("clears a closed ask on every device with a silent background push", async () => {
    const { notifier, transport } = setup();
    expect(await notifier.askClosed({ id: "ask-42", badge: 0 })).toEqual({ delivered: 2 });
    expect(
      transport.calls.map((c) => [c.deviceToken, c.headers.pushType, c.headers.priority]),
    ).toEqual([
      ["aa11", "background", 5],
      ["cc33", "background", 5],
    ]);
    expect(transport.calls.map((c) => c.payload)).toEqual([
      { aps: { "content-available": 1, badge: 0 }, askClosed: "ask-42" },
      { aps: { "content-available": 1, badge: 0 }, askClosed: "ask-42" },
    ]);
  });
});
