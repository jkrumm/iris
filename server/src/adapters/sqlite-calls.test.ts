import { Database } from "bun:sqlite";
import { describe, expect, it } from "bun:test";
import { callCost } from "../call/cost.js";
import { createSqliteCallStore } from "./sqlite-calls.js";
import { createSqliteMemoStore, migrate } from "./sqlite.js";

const AT = "2026-12-30T20:41:33.630Z";

function seeded({ warmUp = false } = {}) {
  const db = new Database(":memory:");
  migrate(db);
  const store = createSqliteCallStore({ db });
  store.begin({
    id: "call-1",
    device: "iphone",
    language: "de",
    threadId: null,
    title: "Anruf",
    headline: "Anruf läuft",
    sessionId: "live-1",
    warmUp,
    at: AT,
  });
  return {
    db,
    store,
    /** A Hermes turn of the call: its memo in `state`, filed to the call. */
    turn(memoId: string, state: string) {
      db.query(
        `INSERT INTO memos (id, mode, device, started_at, state, thread_id, created_at, updated_at)
         VALUES (?, 'hermes', 'iphone', ?, ?, 'call-1', ?, ?)`,
      ).run(memoId, AT, state, AT, AT);
      store.addTask({ memoId, callId: "call-1", preface: null, at: AT });
    },
    step(memoId: string, step: string, status: string, costUsd: number | null) {
      db.query(
        `INSERT INTO memo_steps (memo_id, step, status, started_at, finished_at, cost_usd)
         VALUES (?, ?, ?, ?, ?, ?)`,
      ).run(memoId, step, status, AT, AT, costUsd);
    },
    setState(memoId: string, state: string) {
      db.query("UPDATE memos SET state = ? WHERE id = ?").run(state, memoId);
    },
    /** Read ten seconds after the call's end, or as much later as asked. */
    read(afterMs = 10_000) {
      return callCost(store.costs("call-1"), new Date(Date.parse(AT) + afterMs));
    },
    end() {
      store.end({
        id: "call-1",
        at: AT,
        reason: "client",
        seconds: 60,
        costUsd: 0.1,
        headline: "Anruf, 1:00 Min.",
        timing: null,
      });
    },
  };
}

describe("a call's cost, read from its turns", () => {
  it("counts a turn that ends after the call, and a turn with an unknown cost, once each is known", () => {
    const ctx = seeded();
    ctx.turn("t1", "notified");
    ctx.step("t1", "act", "done", 0.2);
    ctx.step("t1", "summarize", "done", 0.001);
    ctx.turn("t2", "acted");
    ctx.step("t2", "act", "done", 0.05);
    ctx.turn("t3", "notified");
    ctx.step("t3", "act", "done", null);
    ctx.step("t3", "summarize", "done", 0.001);
    ctx.store.end({
      id: "call-1",
      at: AT,
      reason: "provider",
      seconds: 129,
      costUsd: 0.1075,
      headline: "Anruf, 2:09 Min.",
      timing: null,
    });

    expect(ctx.read()).toEqual({
      voiceUsd: 0.1075,
      hermesUsd: 0.202,
      totalUsd: 0.3095,
      complete: false,
      turns: 3,
      incompleteTurns: 1,
      unknownParts: 1,
    });

    // t2 ends after the call: its summary lands and its memo is notified.
    ctx.step("t2", "summarize", "done", 0.002);
    ctx.setState("t2", "notified");
    expect(ctx.read()).toEqual({
      voiceUsd: 0.1075,
      hermesUsd: 0.254,
      totalUsd: 0.3615,
      complete: true,
      turns: 3,
      incompleteTurns: 0,
      unknownParts: 1,
    });
  });

  it("completes a call with a warm-up, a stopped turn and a failed summary", () => {
    const ctx = seeded({ warmUp: true });
    ctx.turn("stopped", "notified");
    ctx.step("stopped", "act", "done", 0.04);
    ctx.step("stopped", "summarize", "done", 0.001);
    ctx.turn("unsummarized", "notified");
    ctx.step("unsummarized", "act", "done", 0.2);
    ctx.step("unsummarized", "summarize", "failed", null);
    ctx.end();
    expect(ctx.read()).toMatchObject({ hermesUsd: 0.241, complete: false, unknownParts: 1 });

    ctx.store.settleWarmUp("call-1", 0.056);
    expect(ctx.read()).toEqual({
      voiceUsd: 0.1,
      hermesUsd: 0.297,
      totalUsd: 0.397,
      complete: true,
      turns: 2,
      incompleteTurns: 0,
      unknownParts: 1,
    });
  });

  it("counts a warm-up that never reports as unknown a minute after the call", () => {
    const ctx = seeded({ warmUp: true });
    ctx.end();
    expect(ctx.read()).toMatchObject({ complete: false, unknownParts: 0 });
    expect(ctx.read(60_000)).toMatchObject({ totalUsd: 0.1, complete: true, unknownParts: 1 });
  });

  it("keeps what a retried turn's earlier attempts spent", () => {
    const ctx = seeded();
    const memos = createSqliteMemoStore({ db: ctx.db, clock: { now: () => new Date(AT) } });
    const retry = (from: "act" | "summarize") => {
      ctx.setState("t1", "failed");
      expect(memos.resetForRetry({ id: "t1", from })).toBe(true);
    };
    const finish = (act: number) => {
      ctx.step("t1", "act", "done", act);
      ctx.step("t1", "summarize", "done", 0.001);
      ctx.setState("t1", "notified");
    };
    ctx.turn("t1", "failed");
    ctx.step("t1", "act", "done", 0.2);
    ctx.end();

    retry("act");
    expect(ctx.read()).toMatchObject({ hermesUsd: 0.2, complete: false, unknownParts: 0 });

    // The second attempt fails without reporting a cost: the third one's total cannot hold it.
    ctx.step("t1", "act", "failed", null);
    retry("act");
    finish(0.05);
    expect(ctx.read()).toMatchObject({ hermesUsd: 0.251, complete: true, unknownParts: 1 });
  });

  it("settles a purged turn as unknown", () => {
    const ctx = seeded();
    ctx.turn("t1", "notified");
    ctx.step("t1", "act", "done", 0.2);
    ctx.step("t1", "summarize", "done", 0.001);
    ctx.store.end({
      id: "call-1",
      at: AT,
      reason: "client",
      seconds: 60,
      costUsd: 0.1,
      headline: "Anruf, 1:00 Min.",
      timing: null,
    });
    ctx.db.query("DELETE FROM memo_steps WHERE memo_id = 't1'").run();
    ctx.db.query("DELETE FROM memos WHERE id = 't1'").run();
    expect(ctx.read()).toEqual({
      voiceUsd: 0.1,
      hermesUsd: 0,
      totalUsd: 0.1,
      complete: true,
      turns: 1,
      incompleteTurns: 0,
      unknownParts: 1,
    });
  });

  it("has no voice cost while the call is live", () => {
    const ctx = seeded();
    ctx.turn("t1", "notified");
    ctx.step("t1", "act", "done", 0.2);
    ctx.step("t1", "summarize", "done", 0.001);
    expect(ctx.read()).toEqual({
      voiceUsd: null,
      hermesUsd: 0.201,
      totalUsd: null,
      complete: false,
      turns: 1,
      incompleteTurns: 0,
      unknownParts: 0,
    });
  });
});
