import { describe, expect, it } from "bun:test";
import { sampleAsk } from "../ask/test-support.js";
import { seedMemo, testStore } from "../memo/test-support.js";
import type { Summary } from "../memo/memo.js";
import { fixedClock } from "../ports/clock.js";
import { fakeApnsTransport } from "../ports/fakes.js";
import { TransientError } from "../ports/transient.js";
import type { ApnsResult } from "../ports/apns.js";
import type { ApnsEnv } from "../ports/devices.js";
import { createApnsNotifier } from "./notifier-apns.js";
import { createSqliteDeviceStore } from "./sqlite-devices.js";

const TOPIC = "com.example.iris";
const summary: Summary = { headline: "Buy milk", detail: "Buy milk tomorrow", spoken: "Buy milk." };
const phone = { device: "iphone", name: "Test iPhone", platform: "ios" as const };

function setup(options: { results?: ApnsResult[]; apnsEnv?: ApnsEnv | null } = {}) {
  const { db, clock, store } = testStore();
  const devices = createSqliteDeviceStore({ db, clock });
  const transport = fakeApnsTransport(options.results ? { results: options.results } : {});
  const lines: { event: string; fields: Record<string, unknown> }[] = [];
  const notifier = createApnsNotifier({
    transport,
    devices,
    topic: TOPIC,
    clock: fixedClock("2026-01-01T12:00:00.000Z"),
    logger: (event, fields) => lines.push({ event, fields: fields ?? {} }),
  });
  const memo = seedMemo(store, "acted", "iphone");
  devices.registerDevice({
    ...phone,
    apnsEnv: options.apnsEnv === undefined ? "production" : options.apnsEnv,
  });
  return { devices, transport, notifier, memo, lines, clock };
}

const events = (lines: { event: string }[]) => lines.map((l) => l.event);

describe("notify", () => {
  it("succeeds and logs when neither token is registered", async () => {
    const { notifier, memo, transport, lines } = setup();
    await notifier.notify({ memo, summary });
    expect(transport.calls).toEqual([]);
    expect(events(lines)).toEqual(["notify.no_token"]);
  });

  it("sends only a done update carrying the alert, then an end without one, to the device's environment", async () => {
    const { notifier, memo, transport, devices } = setup({ apnsEnv: "production" });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    devices.setActivityToken({ memoId: memo.id, token: "bb22" });

    await notifier.notify({ memo, summary });

    expect(
      transport.calls.map((c) => [
        c.deviceToken,
        c.environment,
        c.headers.pushType,
        c.headers.topic,
      ]),
    ).toEqual([
      ["bb22", "production", "liveactivity", `${TOPIC}.push-type.liveactivity`],
      ["bb22", "production", "liveactivity", `${TOPIC}.push-type.liveactivity`],
    ]);
    expect(transport.calls[0]?.payload).toMatchObject({
      aps: {
        event: "update",
        alert: { title: "Iris", body: "Buy milk", sound: "default" },
      },
    });
    expect(transport.calls[1]?.payload).toMatchObject({ aps: { event: "end" } });
    expect(JSON.stringify(transport.calls[1]?.payload)).not.toContain("alert");
  });

  it("only ends the Live Activity of a stopped memo: no alert anywhere", async () => {
    const { notifier, memo, transport, devices } = setup();
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    devices.setActivityToken({ memoId: memo.id, token: "bb22" });

    await notifier.notify({ memo: { ...memo, stopped: true }, summary });

    expect(transport.calls.map((c) => c.payload)).toMatchObject([{ aps: { event: "end" } }]);
    expect(JSON.stringify(transport.calls)).not.toContain("alert");
  });

  it("only ends the Live Activity of a memo sent to a factory chat: no alert anywhere", async () => {
    const { notifier, memo, transport, devices } = setup();
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    devices.setActivityToken({ memoId: memo.id, token: "bb22" });

    await notifier.notify({ memo: { ...memo, to: { chat: 7 } }, summary });

    expect(transport.calls.map((c) => c.payload)).toMatchObject([{ aps: { event: "end" } }]);
    expect(JSON.stringify(transport.calls)).not.toContain("alert");
  });

  it("logs every delivered push with its type, event, alert and sound but not its text", async () => {
    const { notifier, memo, devices, lines } = setup({ apnsEnv: "production" });
    devices.setActivityToken({ memoId: memo.id, token: "bb22" });

    await notifier.phase({ memo });
    await notifier.notify({ memo, summary });

    const sent = lines.filter((l) => l.event === "notify.apns_sent").map((l) => l.fields);
    expect(sent).toEqual([
      {
        memo_id: memo.id,
        device: "iphone",
        kind: "live_activity_update",
        push_type: "liveactivity",
        priority: 5,
        environment: "production",
        event: "update",
        alert_present: false,
        sound: null,
        status: 200,
      },
      {
        memo_id: memo.id,
        device: "iphone",
        kind: "live_activity_done",
        push_type: "liveactivity",
        priority: 10,
        environment: "production",
        event: "update",
        alert_present: true,
        sound: "default",
        status: 200,
      },
      {
        memo_id: memo.id,
        device: "iphone",
        kind: "live_activity_end",
        push_type: "liveactivity",
        priority: 10,
        environment: "production",
        event: "end",
        alert_present: false,
        sound: null,
        status: 200,
      },
    ]);
  });

  it("defaults to the sandbox when the device never reported an environment", async () => {
    const { notifier, memo, transport, devices } = setup({ apnsEnv: null });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    await notifier.notify({ memo, summary });
    expect(transport.calls.map((c) => c.environment)).toEqual(["sandbox"]);
  });

  it("sends only the alert without an activity token, and only the done update and end without an apns token", async () => {
    const a = setup();
    a.devices.registerDevice({ ...phone, apnsToken: "aa11" });
    await a.notifier.notify({ memo: a.memo, summary });
    expect(a.transport.calls.map((c) => c.headers.pushType)).toEqual(["alert"]);

    const b = setup();
    b.devices.setActivityToken({ memoId: b.memo.id, token: "bb22" });
    await b.notifier.notify({ memo: b.memo, summary });
    expect(b.transport.calls.map((c) => c.headers.pushType)).toEqual([
      "liveactivity",
      "liveactivity",
    ]);
  });

  it("logs a rejection and clears a dead alert token without failing", async () => {
    const { notifier, memo, devices, lines } = setup({
      results: [{ ok: false, status: 410, reason: "Unregistered" }],
    });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });

    await notifier.notify({ memo, summary });

    expect(devices.getDevice("iphone")?.apnsToken).toBeNull();
    expect(lines).toEqual([
      {
        event: "notify.apns_rejected",
        fields: {
          memo_id: memo.id,
          device: "iphone",
          kind: "alert",
          status: 410,
          reason: "Unregistered",
        },
      },
    ]);
  });

  it("clears a dead activity token on BadDeviceToken but keeps the alert token", async () => {
    const { notifier, memo, devices } = setup({
      results: [{ ok: false, status: 400, reason: "BadDeviceToken" }],
    });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    devices.setActivityToken({ memoId: memo.id, token: "bb22" });

    await notifier.notify({ memo, summary });

    expect(devices.getActivityToken(memo.id)).toBeNull();
    expect(devices.getDevice("iphone")?.apnsToken).toBe("aa11");
  });

  it("keeps the alert token on BadDeviceToken when the device never reported an environment", async () => {
    const { notifier, memo, devices, transport, lines } = setup({
      apnsEnv: null,
      results: [{ ok: false, status: 400, reason: "BadDeviceToken" }],
    });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });

    await notifier.notify({ memo, summary });

    expect(transport.calls.map((c) => c.environment)).toEqual(["sandbox"]);
    expect(devices.getDevice("iphone")?.apnsToken).toBe("aa11");
    expect(lines).toHaveLength(1);
    expect(lines[0]?.event).toBe("notify.apns_rejected");
    expect(lines[0]?.fields["hint"]).toContain("apnsEnv is unknown");
  });

  it.each(["sandbox", "production"] as const)(
    "clears the alert token on BadDeviceToken when the %s environment was registered",
    async (apnsEnv) => {
      const { notifier, memo, devices, lines } = setup({
        apnsEnv,
        results: [{ ok: false, status: 400, reason: "BadDeviceToken" }],
      });
      devices.registerDevice({ ...phone, apnsToken: "aa11" });

      await notifier.notify({ memo, summary });

      expect(devices.getDevice("iphone")?.apnsToken).toBeNull();
      expect(lines[0]?.fields).not.toHaveProperty("hint");
    },
  );

  it("clears the alert token on 410 even when the environment is unknown", async () => {
    const { notifier, memo, devices } = setup({
      apnsEnv: null,
      results: [{ ok: false, status: 410, reason: "BadDeviceToken" }],
    });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });

    await notifier.notify({ memo, summary });

    expect(devices.getDevice("iphone")?.apnsToken).toBeNull();
  });

  it("keeps a dead-looking activity token too while the environment is unknown", async () => {
    const { notifier, memo, devices } = setup({
      apnsEnv: null,
      results: [{ ok: false, status: 400, reason: "BadDeviceToken" }],
    });
    devices.setActivityToken({ memoId: memo.id, token: "bb22" });

    await notifier.notify({ memo, summary });

    expect(devices.getActivityToken(memo.id)).toBe("bb22");
  });

  it("clears the alert token without touching lastSeenAt", async () => {
    const { notifier, memo, devices, clock } = setup({
      results: [{ ok: false, status: 410, reason: "Unregistered" }],
    });
    const before = devices.registerDevice({ ...phone, apnsToken: "aa11" });
    clock.advance(60_000);

    await notifier.notify({ memo, summary });

    const after = devices.getDevice("iphone");
    expect(after?.apnsToken).toBeNull();
    expect(after?.lastSeenAt).toBe(before.lastSeenAt);
    expect(after?.updatedAt).toBe(before.updatedAt);
  });

  it("sends the alert with the memo id as collapse id so a retry replaces the banner", async () => {
    const { notifier, memo, devices, transport } = setup({
      results: [{ ok: false, status: 503, reason: "ServiceUnavailable" }],
    });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });

    await expect(notifier.notify({ memo, summary })).rejects.toThrow("503");
    await notifier.notify({ memo, summary });

    const alerts = transport.calls.filter((c) => c.headers.pushType === "alert");
    expect(alerts.map((c) => c.headers.collapseId)).toEqual([memo.id, memo.id]);
  });

  it("does not clear a token that was replaced while the push was in flight", async () => {
    const { notifier, memo, devices, transport } = setup({
      results: [{ ok: false, status: 410, reason: "Unregistered" }],
    });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    const send = transport.send;
    transport.send = async (params) => {
      const result = await send(params);
      devices.registerDevice({ ...phone, apnsToken: "fresh" });
      return result;
    };

    await notifier.notify({ memo, summary });

    expect(devices.getDevice("iphone")?.apnsToken).toBe("fresh");
  });

  it("keeps the tokens and succeeds on a non-token 4xx such as a provider auth error", async () => {
    const { notifier, memo, devices, lines } = setup({
      results: [{ ok: false, status: 403, reason: "InvalidProviderToken" }],
    });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });

    await notifier.notify({ memo, summary });

    expect(devices.getDevice("iphone")?.apnsToken).toBe("aa11");
    expect(events(lines)).toEqual(["notify.apns_rejected"]);
  });

  it.each([
    [0, "connection reset"],
    [429, "TooManyRequests"],
    [500, "InternalServerError"],
    [503, "ServiceUnavailable"],
    [403, "ExpiredProviderToken"],
  ])("throws on a transient failure (%d %s) so the step can be retried", async (status, reason) => {
    const { notifier, memo, devices } = setup({ results: [{ ok: false, status, reason }] });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });

    const error = await notifier.notify({ memo, summary }).catch((e: unknown) => e);
    expect(error).toBeInstanceOf(TransientError);
    expect((error as Error).message).toBe(`apns: ${status} ${reason}`);
    expect(devices.getDevice("iphone")?.apnsToken).toBe("aa11");
  });

  it("throws without an alert when the done update failed transiently, and a retry sends the done update and the end", async () => {
    const { notifier, memo, devices, transport } = setup({
      results: [{ ok: false, status: 503, reason: "ServiceUnavailable" }],
    });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    devices.setActivityToken({ memoId: memo.id, token: "bb22" });

    await expect(notifier.notify({ memo, summary })).rejects.toThrow("503");
    await notifier.notify({ memo, summary });
    expect(transport.calls.map((c) => c.headers.pushType)).toEqual([
      "liveactivity",
      "liveactivity",
      "liveactivity",
    ]);
  });

  it("falls back to the alert, without an end, when the done update is refused for good (the activity is gone)", async () => {
    const { notifier, memo, devices, transport } = setup({
      results: [{ ok: false, status: 410, reason: "Unregistered" }],
    });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    devices.setActivityToken({ memoId: memo.id, token: "bb22" });

    await notifier.notify({ memo, summary });

    expect(transport.calls.map((c) => c.headers.pushType)).toEqual(["liveactivity", "alert"]);
    expect(devices.getActivityToken(memo.id)).toBeNull();
    expect(devices.getDevice("iphone")?.apnsToken).toBe("aa11");
  });
});

describe("notify with an ask", () => {
  const ask = sampleAsk({
    id: "ask-1",
    request: { from: "Hermes", question: "Soll ich starten?" },
    link: { memoId: "m", threadId: "t" },
  });

  it("sends the ask's alert to every device and an end without an alert, and no memo alert", async () => {
    const { notifier, memo, transport, devices } = setup();
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    devices.registerDevice({
      device: "macbook",
      name: "Mac",
      platform: "macos",
      apnsToken: "cc33",
    });
    devices.setActivityToken({ memoId: memo.id, token: "bb22" });

    await notifier.notify({ memo, summary, ask: { ask, badge: 3 } });

    const sent = transport.calls.map((c) => ({
      token: c.deviceToken,
      type: c.headers.pushType,
      category: (c.payload["aps"] as { category?: string }).category,
      event: (c.payload["aps"] as { event?: string }).event,
      alert: (c.payload["aps"] as { alert?: unknown }).alert !== undefined,
      collapse: c.headers.collapseId,
    }));
    expect(sent).toEqual([
      {
        token: "bb22",
        type: "liveactivity",
        category: undefined,
        event: "end",
        alert: false,
        collapse: undefined,
      },
      {
        token: "aa11",
        type: "alert",
        category: "ASK",
        event: undefined,
        alert: true,
        collapse: "ask-1",
      },
      {
        token: "cc33",
        type: "alert",
        category: "ASK",
        event: undefined,
        alert: true,
        collapse: "ask-1",
      },
    ]);
    expect(transport.calls[1]?.payload).toMatchObject({
      aps: { badge: 3, alert: { title: "Hermes", body: "Soll ich starten?" } },
      ask: { id: "ask-1" },
    });
  });

  it("logs no no_token when a device held a token and its push was refused", async () => {
    const { notifier, memo, devices, lines } = setup({
      results: [{ ok: false, status: 410, reason: "Unregistered" }],
    });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    await notifier.notify({ memo, summary, ask: { ask, badge: 1 } });
    expect(events(lines)).toEqual(["notify.apns_rejected"]);
  });

  it("logs and sends nothing when no device has a token", async () => {
    const { notifier, memo, transport, lines } = setup();
    await notifier.notify({ memo, summary, ask: { ask, badge: 1 } });
    expect(transport.calls).toEqual([]);
    expect(events(lines)).toEqual(["notify.no_token"]);
  });
});

describe("announce", () => {
  it("sends the notice to every device with a token, each in its own environment, and skips one without", async () => {
    const { notifier, transport, devices, lines } = setup({ apnsEnv: "production" });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    devices.registerDevice({
      device: "ipad",
      name: "iPad",
      platform: "ios",
      apnsToken: "bb22",
      apnsEnv: null,
    });
    devices.registerDevice({ device: "mac", name: "Mac", platform: "macos" });

    const result = await notifier.announce({
      title: "Session done",
      body: "All green",
      key: "s-1",
    });

    expect(result).toEqual({ delivered: 2 });
    expect(
      transport.calls.map((c) => [c.deviceToken, c.environment, c.headers.collapseId]),
    ).toEqual([
      ["aa11", "production", "s-1"],
      ["bb22", "sandbox", "s-1"],
    ]);
    expect(transport.calls[0]?.payload).toMatchObject({
      aps: { alert: { title: "Session done", body: "All green" }, "thread-id": "notice" },
    });
    expect(lines.map((l) => l.fields["kind"])).toEqual(["notice", "notice"]);
    expect(JSON.stringify(lines)).not.toContain("All green");
  });

  it("delivers zero and sends nothing when no device has a token", async () => {
    const { notifier, transport } = setup();
    expect(await notifier.announce({ title: "t", body: "b" })).toEqual({ delivered: 0 });
    expect(transport.calls).toEqual([]);
  });

  it("clears a dead token and does not count it", async () => {
    const { notifier, devices, lines } = setup({
      results: [{ ok: false, status: 410, reason: "Unregistered" }],
    });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    expect(await notifier.announce({ title: "t", body: "b" })).toEqual({ delivered: 0 });
    expect(devices.getDevice("iphone")?.apnsToken).toBeNull();
    expect(events(lines)).toEqual(["notify.apns_rejected"]);
    expect(lines[0]?.fields).toMatchObject({ device: "iphone", status: 410 });
  });

  it("never throws on a transient failure or a thrown send, and delivers the other devices", async () => {
    const { notifier, transport, devices, lines } = setup({
      results: [{ ok: false, status: 503, reason: "ServiceUnavailable" }],
    });
    devices.registerDevice({ ...phone, apnsToken: "aa11" });
    devices.registerDevice({ device: "ipad", name: "iPad", platform: "ios", apnsToken: "bb22" });

    expect(await notifier.announce({ title: "t", body: "b" })).toEqual({ delivered: 1 });
    expect(devices.getDevice("iphone")?.apnsToken).toBe("aa11");
    expect(events(lines)).toEqual(["notify.apns_transient", "notify.apns_sent"]);

    transport.send = async () => {
      throw new Error("boom");
    };
    expect(await notifier.announce({ title: "t", body: "b" })).toEqual({ delivered: 0 });
  });
});

describe("phase", () => {
  it("does nothing without an activity token", async () => {
    const { notifier, memo, transport } = setup();
    await notifier.phase({ memo });
    expect(transport.calls).toEqual([]);
  });

  it("sends a priority 5 update with the current content state", async () => {
    const { notifier, memo, transport, devices } = setup();
    devices.setActivityToken({ memoId: memo.id, token: "bb22" });
    await notifier.phase({ memo });
    expect(transport.calls).toHaveLength(1);
    expect(transport.calls[0]).toMatchObject({
      deviceToken: "bb22",
      headers: { priority: 5, pushType: "liveactivity" },
      payload: { aps: { event: "update", "content-state": { phase: "processing" } } },
    });
  });

  it("carries the step title as the headline of a processing update, and only there", async () => {
    const { notifier, memo, transport, devices } = setup();
    devices.setActivityToken({ memoId: memo.id, token: "bb22" });
    await notifier.phase({ memo, stepTitle: "Web search" });
    expect(transport.calls[0]).toMatchObject({
      payload: {
        aps: { "content-state": { phase: "processing", headline: "Web search" } },
      },
    });
  });

  it("never throws: a transient failure is logged, a dead token cleared, a thrown send swallowed", async () => {
    const { notifier, memo, transport, devices, lines } = setup({
      results: [
        { ok: false, status: 503, reason: "ServiceUnavailable" },
        { ok: false, status: 410, reason: "Unregistered" },
      ],
    });
    devices.setActivityToken({ memoId: memo.id, token: "bb22" });

    await notifier.phase({ memo });
    expect(devices.getActivityToken(memo.id)).toBe("bb22");
    await notifier.phase({ memo });
    expect(devices.getActivityToken(memo.id)).toBeNull();

    transport.send = async () => {
      throw new Error("boom");
    };
    devices.setActivityToken({ memoId: memo.id, token: "cc33" });
    await notifier.phase({ memo });

    expect(events(lines)).toEqual([
      "notify.apns_transient",
      "notify.apns_rejected",
      "notify.phase_failed",
    ]);
  });
});
