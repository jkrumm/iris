import { describe, expect, it } from "bun:test";
import { sampleAsk } from "../ask/test-support.js";
import type { Summary } from "../memo/memo.js";
import { seedMemo, testStore } from "../memo/test-support.js";
import { fixedClock } from "../ports/clock.js";
import { fakeApnsTransport } from "../ports/fakes.js";
import { createApnsNotifier } from "./notifier-apns.js";
import { createMemoryPresence } from "./presence-memory.js";
import { createSqliteDeviceStore } from "./sqlite-devices.js";

const TOPIC = "com.example.iris";
const summary: Summary = { headline: "Buy milk", detail: "Buy milk tomorrow", spoken: "Buy milk." };
const PHONE_TOKEN = "aa11";
const MAC_TOKEN = "cc33";

function setup(options: { macToken?: boolean } = {}) {
  const { db, clock, store } = testStore();
  const devices = createSqliteDeviceStore({ db, clock });
  devices.registerDevice({
    device: "iphone",
    name: "iPhone",
    platform: "ios",
    apnsEnv: "production",
    apnsToken: PHONE_TOKEN,
  });
  devices.registerDevice({
    device: "macbook",
    name: "Mac",
    platform: "macos",
    apnsEnv: "production",
    ...(options.macToken !== false && { apnsToken: MAC_TOKEN }),
  });
  const presence = createMemoryPresence({ clock });
  const transport = fakeApnsTransport();
  const lines: string[] = [];
  const notifier = createApnsNotifier({
    transport,
    devices,
    topic: TOPIC,
    clock: fixedClock("2026-01-01T12:00:00.000Z"),
    presence,
    logger: (event) => lines.push(event),
  });
  const macActive = () =>
    presence.set({ device: "macbook", activeUntil: new Date(clock.now().getTime() + 120_000) });
  const tokens = () => transport.calls.map((c) => c.deviceToken).sort();
  return { notifier, transport, store, clock, presence, macActive, tokens, lines };
}

/** The three states of the Mac a push can meet. */
const states = {
  inactive: () => {},
  active: (s: ReturnType<typeof setup>) => s.macActive(),
  expired: (s: ReturnType<typeof setup>) => {
    s.macActive();
    s.clock.advance(5 * 60_000);
  },
};

describe("a reply to a memo recorded on a Mac", () => {
  for (const [name, arrange] of Object.entries(states)) {
    it(`never rings the phone (Mac ${name})`, async () => {
      const s = setup();
      arrange(s);
      await s.notifier.notify({ memo: seedMemo(s.store, "acted", "macbook"), summary });
      expect(s.tokens()).toEqual([MAC_TOKEN]);
    });
  }
});

describe("a reply to a memo recorded on the phone", () => {
  for (const [name, arrange] of Object.entries(states)) {
    it(`is always sent to the phone (Mac ${name})`, async () => {
      const s = setup();
      arrange(s);
      await s.notifier.notify({ memo: seedMemo(s.store, "acted", "iphone"), summary });
      expect(s.tokens()).toEqual([PHONE_TOKEN]);
    });
  }
});

describe("a post", () => {
  const post = { postId: "m1", threadId: "t1", title: "Usage", body: "The week is in." };

  it("reaches every device, collapsed per conversation, and names it", async () => {
    const s = setup();
    expect(await s.notifier.post(post)).toEqual({ delivered: 2 });
    expect(s.tokens()).toEqual([PHONE_TOKEN, MAC_TOKEN]);
    expect(s.transport.calls[0]?.headers.collapseId).toBe("t1");
    expect(s.transport.calls[0]?.payload).toMatchObject({ memo: "m1", thread: "t1" });
  });

  it("goes to a Mac in use alone", async () => {
    const s = setup();
    s.macActive();
    await s.notifier.post(post);
    expect(s.tokens()).toEqual([MAC_TOKEN]);
  });

  it("is held from the phone while a Mac without a token is in use: the Mac shows it itself", async () => {
    const s = setup({ macToken: false });
    s.macActive();
    expect(await s.notifier.post(post)).toEqual({ delivered: 0 });
    expect(s.tokens()).toEqual([]);
    expect(s.lines).toContain("notify.held_for_mac");
  });
});

describe("a question", () => {
  for (const [name, arrange] of Object.entries(states)) {
    it(`always reaches every device (Mac ${name})`, async () => {
      const s = setup();
      arrange(s);
      await s.notifier.askAlert({ ask: sampleAsk({ id: "ask-1" }), badge: 1, reminder: false });
      expect(s.tokens()).toEqual([PHONE_TOKEN, MAC_TOKEN]);
    });

    it(`in a reply of a Mac memo reaches every device (Mac ${name})`, async () => {
      const s = setup();
      arrange(s);
      const memo = seedMemo(s.store, "acted", "macbook");
      await s.notifier.notify({
        memo,
        summary,
        ask: { ask: sampleAsk({ id: "ask-1" }), badge: 1 },
      });
      expect(s.tokens()).toEqual([PHONE_TOKEN, MAC_TOKEN]);
    });
  }
});

describe("a banner of POST /v1/notify", () => {
  it("goes to the Mac alone while it is active", async () => {
    const s = setup();
    s.macActive();
    expect(await s.notifier.announce({ title: "Done", body: "Build finished" })).toEqual({
      delivered: 1,
    });
    expect(s.tokens()).toEqual([MAC_TOKEN]);
    expect(s.lines).toContain("notify.held_for_mac");
  });

  for (const name of ["inactive", "expired"] as const) {
    it(`goes to every device while the Mac is ${name}`, async () => {
      const s = setup();
      states[name](s);
      expect(await s.notifier.announce({ title: "Done", body: "Build finished" })).toEqual({
        delivered: 2,
      });
      expect(s.tokens()).toEqual([PHONE_TOKEN, MAC_TOKEN]);
    });
  }

  it("goes to every device when the active Mac holds no APNs token, so it is never lost", async () => {
    const s = setup({ macToken: false });
    s.macActive();
    expect(await s.notifier.announce({ title: "Done", body: "Build finished" })).toEqual({
      delivered: 1,
    });
    expect(s.tokens()).toEqual([PHONE_TOKEN]);
    expect(s.lines).toContain("notify.hold_unreachable");
  });

  it("goes to every device after the Mac cleared its presence", async () => {
    const s = setup();
    s.macActive();
    s.presence.set({ device: "macbook", activeUntil: null });
    await s.notifier.announce({ title: "Done", body: "Build finished" });
    expect(s.tokens()).toEqual([PHONE_TOKEN, MAC_TOKEN]);
  });
});
