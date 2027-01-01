import { Database } from "bun:sqlite";
import { describe, expect, it } from "bun:test";
import { callCost } from "../call/cost.js";
import { createSqliteCallStore } from "./sqlite-calls.js";
import { migrate } from "./sqlite.js";

const AT = "2026-12-30T20:41:33.630Z";

function seeded() {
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
        "INSERT INTO memo_steps (memo_id, step, status, started_at, cost_usd) VALUES (?, ?, ?, ?, ?)",
      ).run(memoId, step, status, AT, costUsd);
    },
    setState(memoId: string, state: string) {
      db.query("UPDATE memos SET state = ? WHERE id = ?").run(state, memoId);
    },
    read() {
      const { voiceUsd, turns } = store.costs("call-1");
      return callCost(voiceUsd, turns);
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
    });

    expect(ctx.read()).toEqual({
      voiceUsd: 0.1075,
      hermesUsd: 0.201,
      totalUsd: 0.3085,
      complete: false,
      turns: 3,
      incompleteTurns: 2,
    });

    // t2 ends after the call: its summary lands and its memo is notified.
    ctx.step("t2", "summarize", "done", 0.002);
    ctx.setState("t2", "notified");
    expect(ctx.read()).toMatchObject({
      hermesUsd: 0.253,
      totalUsd: 0.3605,
      complete: false,
      incompleteTurns: 1,
    });

    ctx.db
      .query("UPDATE memo_steps SET cost_usd = 0.01 WHERE memo_id = 't3' AND step = 'act'")
      .run();
    expect(ctx.read()).toEqual({
      voiceUsd: 0.1075,
      hermesUsd: 0.264,
      totalUsd: 0.3715,
      complete: true,
      turns: 3,
      incompleteTurns: 0,
    });
  });

  it("keeps a purged turn as unknown, so the call stays incomplete", () => {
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
    });
    ctx.db.query("DELETE FROM memo_steps WHERE memo_id = 't1'").run();
    ctx.db.query("DELETE FROM memos WHERE id = 't1'").run();
    expect(ctx.read()).toEqual({
      voiceUsd: 0.1,
      hermesUsd: 0,
      totalUsd: 0.1,
      complete: false,
      turns: 1,
      incompleteTurns: 1,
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
    });
  });
});
