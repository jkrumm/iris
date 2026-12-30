import { describe, expect, it } from "bun:test";
import { seedMemo, testStore } from "../memo/test-support.js";
import type { Memo, MemoState } from "../memo/memo.js";
import {
  buildAlert,
  buildPostAlert,
  buildLiveActivityDone,
  buildLiveActivityEnd,
  buildLiveActivityUpdate,
  buildNotice,
  MAX_PAYLOAD_BYTES,
  phaseOf,
  kindChip,
  truncate,
} from "./payloads.js";

const TOPIC = "com.example.iris";
const NOW = new Date("2026-01-01T12:00:00.000Z");
const NOW_SECONDS = 1767268800;

const summary = { headline: "Buy milk", detail: "Buy milk tomorrow", spoken: "Buy milk." };

function memoWith(patch: Partial<Memo> = {}): Memo {
  const { store } = testStore();
  return { ...seedMemo(store, "acted"), ...patch };
}

const bytes = (value: unknown) => new TextEncoder().encode(JSON.stringify(value)).length;

describe("post alerts", () => {
  it("keeps one banner per post and stacks a conversation's", () => {
    const [one, two] = ["post-1", "post-2"].map((postId) =>
      buildPostAlert({ topic: TOPIC, postId, threadId: "t1", title: "Usage", body: "In." }),
    );
    expect([one?.headers.collapseId, two?.headers.collapseId]).toEqual(["post-1", "post-2"]);
    for (const alert of [one, two]) {
      expect(alert?.payload).toMatchObject({ aps: { "thread-id": "t1" } });
    }
  });
});

describe("alert", () => {
  it("carries the kind chip, the headline and the rich-notification keys", () => {
    const memo = memoWith({ kind: "note" });
    expect(buildAlert({ topic: TOPIC, memo, summary })).toEqual({
      headers: { topic: TOPIC, pushType: "alert", priority: 10, collapseId: memo.id },
      payload: {
        aps: {
          alert: { title: "Note", body: "Buy milk" },
          "mutable-content": 1,
          category: "MEMO_DONE",
          "thread-id": "memo",
          sound: "default",
        },
        memo: memo.id,
      },
    });
  });

  it("collapses re-sends by memo id within the APNs 64-byte limit", () => {
    const memo = memoWith();
    const { headers } = buildAlert({ topic: TOPIC, memo, summary });
    expect(headers.collapseId).toBe(memo.id);
    expect(new TextEncoder().encode(headers.collapseId).length).toBeLessThanOrEqual(64);
  });

  it("falls back to Iris without a kind and never leaks transcript, reply, detail or spoken text", () => {
    const memo = memoWith({
      kind: null,
      transcript: "secret transcript",
      replyText: "secret reply",
    });
    const { payload } = buildAlert({ topic: TOPIC, memo, summary });
    const json = JSON.stringify(payload);
    expect((payload["aps"] as { alert: { title: string } }).alert.title).toBe("Iris");
    for (const secret of ["secret", "tomorrow", "Buy milk."]) expect(json).not.toContain(secret);
  });

  it("stays under 4 KB for hostile input", () => {
    const memo = memoWith({ kind: "𝒳".repeat(500) });
    const huge = { headline: "\u0001𝒳".repeat(5000), detail: "d".repeat(9000), spoken: "s" };
    const { payload } = buildAlert({ topic: TOPIC, memo, summary: huge });
    expect(bytes(payload)).toBeLessThan(MAX_PAYLOAD_BYTES);
  });
});

describe("notice", () => {
  it("is a plain alert: title, body, sound, its own thread and nothing to deep-link to", () => {
    expect(
      buildNotice({ topic: TOPIC, title: "Session done", body: "Tests are green", key: "s-1" }),
    ).toEqual({
      headers: { topic: TOPIC, pushType: "alert", priority: 10, collapseId: "s-1" },
      payload: {
        aps: {
          alert: { title: "Session done", body: "Tests are green" },
          sound: "default",
          "thread-id": "notice",
        },
      },
    });
  });

  it("omits the collapse id without a key", () => {
    const { headers } = buildNotice({ topic: TOPIC, title: "t", body: "b" });
    expect(headers).toEqual({ topic: TOPIC, pushType: "alert", priority: 10 });
  });

  it("truncates the title to 100 and the body to 200 code points without splitting a surrogate pair", () => {
    const { payload } = buildNotice({
      topic: TOPIC,
      title: "𝒳".repeat(150),
      body: "𝒳".repeat(300),
    });
    const { alert } = payload["aps"] as { alert: { title: string; body: string } };
    expect(Array.from(alert.title)).toHaveLength(100);
    expect(alert.title.endsWith("…")).toBe(true);
    expect(Array.from(alert.body)).toHaveLength(200);
    expect(alert.title).not.toMatch(/[\ud800-\udbff](?![\udc00-\udfff])/);
  });

  it("clips the collapse id to 64 bytes on a code point boundary", () => {
    const { headers } = buildNotice({ topic: TOPIC, title: "t", body: "b", key: "𝒳".repeat(40) });
    expect(new TextEncoder().encode(headers.collapseId).length).toBeLessThanOrEqual(64);
    expect(headers.collapseId).toBe("𝒳".repeat(16));
  });

  it("stays under 4 KB for hostile input", () => {
    const { payload } = buildNotice({
      topic: TOPIC,
      title: "𝒳".repeat(5000),
      body: "𝒳".repeat(9000),
    });
    expect(bytes(payload)).toBeLessThan(MAX_PAYLOAD_BYTES);
  });
});

describe("Live Activity update", () => {
  it("is priority 5 on the liveactivity topic with a bare processing state", () => {
    const memo = memoWith({ state: "received" as MemoState, summary: null, kind: null });
    expect(buildLiveActivityUpdate({ topic: TOPIC, memo, now: NOW })).toEqual({
      headers: {
        topic: `${TOPIC}.push-type.liveactivity`,
        pushType: "liveactivity",
        priority: 5,
      },
      payload: {
        aps: {
          timestamp: NOW_SECONDS,
          event: "update",
          "content-state": { phase: "processing", hasReply: false },
        },
      },
    });
  });

  it("adds the kind chip, the headline and hasReply once known, with no inputName", () => {
    const memo = memoWith({ kind: "note", replyText: "ok", summary });
    const { payload } = buildLiveActivityUpdate({ topic: TOPIC, memo, now: NOW });
    expect((payload["aps"] as { "content-state": unknown })["content-state"]).toEqual({
      phase: "processing",
      routeChip: "Note",
      headline: "Buy milk",
      hasReply: true,
    });
  });

  it("caps the headline at 60 characters and stays under 4 KB", () => {
    const memo = memoWith({ summary: { ...summary, headline: "x".repeat(500) } });
    const { payload } = buildLiveActivityUpdate({ topic: TOPIC, memo, now: NOW });
    const state = (payload["aps"] as { "content-state": { headline: string } })["content-state"];
    expect(Array.from(state.headline)).toHaveLength(60);
    expect(bytes(payload)).toBeLessThan(MAX_PAYLOAD_BYTES);
  });

  it("maps every memo state to the client phase", () => {
    const phases: Record<MemoState, string> = {
      receiving: "processing",
      received: "processing",
      transcribed: "processing",
      routed: "processing",
      acted: "processing",
      summarized: "processing",
      needs_route: "processing",
      notified: "done",
      failed: "failed",
    };
    for (const [state, phase] of Object.entries(phases)) {
      expect(phaseOf(state as MemoState)).toBe(phase as ReturnType<typeof phaseOf>);
    }
  });
});

describe("Live Activity done update", () => {
  it("is an update at priority 10 carrying the alert with the sound and the final state", () => {
    const memo = memoWith({ kind: "note", replyText: "ok" });
    expect(buildLiveActivityDone({ topic: TOPIC, memo, summary, now: NOW })).toEqual({
      headers: {
        topic: `${TOPIC}.push-type.liveactivity`,
        pushType: "liveactivity",
        priority: 10,
      },
      payload: {
        aps: {
          timestamp: NOW_SECONDS,
          event: "update",
          "content-state": {
            phase: "done",
            routeChip: "Note",
            headline: "Buy milk",
            hasReply: true,
          },
          alert: { title: "Note", body: "Buy milk", sound: "default" },
        },
      },
    });
  });

  it("titles the alert Iris without a kind", () => {
    const { payload } = buildLiveActivityDone({
      topic: TOPIC,
      memo: memoWith({}),
      summary,
      now: NOW,
    });
    expect(payload).toMatchObject({ aps: { alert: { title: "Iris" } } });
  });

  it("stays under 4 KB", () => {
    const huge = { headline: "𝒳".repeat(5000), detail: "d", spoken: "s" };
    const { payload } = buildLiveActivityDone({
      topic: TOPIC,
      memo: memoWith({ kind: "r".repeat(500) }),
      summary: huge,
      now: NOW,
    });
    expect(bytes(payload)).toBeLessThan(MAX_PAYLOAD_BYTES);
  });
});

describe("Live Activity end", () => {
  it("carries no alert, is stamped one second after the done update and dismisses 15 minutes later", () => {
    const memo = memoWith({ kind: "note", replyText: "ok" });
    expect(buildLiveActivityEnd({ topic: TOPIC, memo, summary, now: NOW })).toEqual({
      headers: {
        topic: `${TOPIC}.push-type.liveactivity`,
        pushType: "liveactivity",
        priority: 10,
      },
      payload: {
        aps: {
          timestamp: NOW_SECONDS + 1,
          event: "end",
          "dismissal-date": NOW_SECONDS + 900,
          "content-state": {
            phase: "done",
            routeChip: "Note",
            headline: "Buy milk",
            hasReply: true,
          },
        },
      },
    });
  });
});

describe("helpers", () => {
  it("truncates by code point", () => {
    expect(truncate("abc", 3)).toBe("abc");
    expect(truncate("abcd", 3)).toBe("ab…");
    expect(truncate("𝒳𝒳𝒳", 2)).toBe("𝒳…");
  });

  it("capitalises the kind, caps it at 30 code points and ignores an absent one", () => {
    expect(kindChip("note")).toBe("Note");
    expect(Array.from(kindChip("k".repeat(100)) as string)).toHaveLength(30);
    expect(kindChip(null)).toBeNull();
    expect(kindChip("")).toBeNull();
  });
});
