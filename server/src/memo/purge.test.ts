import { describe, expect, it } from "bun:test";
import { fakeAssetStore, fakeSpeechCache } from "../ports/fakes.js";
import { createAudioRetention } from "./audio-retention.js";
import { MEMO_RETENTION_MS, PURGE_AFTER_MS, type MemoState } from "./memo.js";
import { createPurger } from "./purge.js";
import {
  captureLogs,
  fakeAudio,
  markFailed,
  seedMemo,
  testStore,
  transition,
} from "./test-support.js";

const bytes = new Uint8Array([1, 2, 3]);

/** A repeating timer the test fires by hand: `fire()` runs the tick while it is armed. */
function manualTimer() {
  let tick: (() => void) | undefined;
  return {
    every(_ms: number, fn: () => void) {
      tick = fn;
      return () => {
        tick = undefined;
      };
    },
    fire() {
      tick?.();
    },
  };
}

function setup() {
  const ctx = testStore();
  const timer = manualTimer();
  const audio = fakeAudio();
  const speechCache = fakeSpeechCache();
  const assets = fakeAssetStore();
  const purger = createPurger({
    store: ctx.store,
    audio,
    speechCache,
    assets,
    retention: createAudioRetention({ store: ctx.store, audio, clock: ctx.clock }),
    clock: ctx.clock,
    timer,
  });
  /** A notified memo with a segment, a combined recording and speech, deleted now. */
  const deletedMemo = async () => {
    const { id } = seedMemo(ctx.store, "notified");
    ctx.store.recordSegment({ id, index: 0, bytes: bytes.length, sha256: "x" });
    await audio.put({ id, index: 0, bytes });
    await audio.putCombined({ id, bytes });
    await speechCache.put({ memoId: id, text: "hi", bytes });
    await assets.put({ memoId: id, assetId: "a-1", bytes });
    ctx.store.markDeleted({ id, at: ctx.clock.now().toISOString() });
    return id;
  };
  return { ...ctx, audio, speechCache, assets, timer, purger, deletedMemo };
}

describe("image sweep", () => {
  function withImages() {
    const ctx = setup();
    const sweeps: number[] = [];
    const purger = createPurger({
      store: ctx.store,
      audio: ctx.audio,
      speechCache: ctx.speechCache,
      assets: ctx.assets,
      retention: createAudioRetention({ store: ctx.store, audio: ctx.audio, clock: ctx.clock }),
      images: {
        sweep: async () => {
          sweeps.push(ctx.clock.now().getTime());
          return { removed: 0, kept: 0 };
        },
      },
      clock: ctx.clock,
    });
    return { ...ctx, purger, sweeps };
  }

  it("sweeps the images on the first pass, then every ten minutes or after a purge", async () => {
    const { purger, sweeps, clock, deletedMemo } = withImages();
    await purger.sweep();
    await purger.sweep();
    expect(sweeps).toHaveLength(1);
    clock.advance(10 * 60_000);
    await purger.sweep();
    expect(sweeps).toHaveLength(2);
    await deletedMemo();
    clock.advance(PURGE_AFTER_MS);
    await purger.sweep();
    expect(sweeps).toHaveLength(3);
  });

  it("logs a failed image sweep and still purges", async () => {
    const ctx = setup();
    const id = await ctx.deletedMemo();
    ctx.clock.advance(PURGE_AFTER_MS);
    const purger = createPurger({
      store: ctx.store,
      audio: ctx.audio,
      speechCache: ctx.speechCache,
      assets: ctx.assets,
      retention: createAudioRetention({ store: ctx.store, audio: ctx.audio, clock: ctx.clock }),
      images: { sweep: async () => Promise.reject(new Error("disk")) },
      clock: ctx.clock,
    });
    const { result, lines } = await captureLogs(() => purger.sweep());
    expect(result).toEqual([id]);
    expect(lines.find((l) => l["event"] === "memo.image_sweep_failed")).toMatchObject({
      error: "Error: disk",
    });
  });
});

describe("sweep", () => {
  it("keeps a deleted memo until its undo window is over", async () => {
    const { store, clock, audio, purger, deletedMemo } = setup();
    const id = await deletedMemo();
    clock.advance(PURGE_AFTER_MS - 1);
    expect(await purger.sweep()).toEqual([]);
    expect(store.getMemo(id)).not.toBeNull();
    expect(audio.files.size).toBe(1);
  });

  it("removes the audio, the speech, the reply assets and the rows once the window is over, and logs it", async () => {
    const { store, clock, audio, speechCache, assets, purger, deletedMemo, db } = setup();
    const id = await deletedMemo();
    const kept = seedMemo(store, "notified").id;
    clock.advance(PURGE_AFTER_MS);
    const { result, lines } = await captureLogs(() => purger.sweep());
    expect(result).toEqual([id]);
    expect(lines.filter((l) => l["event"] === "memo.purged")).toEqual([
      expect.objectContaining({ memo_id: id }),
    ]);
    expect(store.getMemo(id)).toBeNull();
    expect(store.getMemo(kept)).not.toBeNull();
    expect(audio.files.size).toBe(0);
    expect(audio.combined.size).toBe(0);
    expect(speechCache.entries.size).toBe(0);
    expect(assets.files.size).toBe(0);
    expect(db.query("SELECT * FROM segments WHERE memo_id = ?").all(id)).toEqual([]);
    expect(db.query("SELECT * FROM memo_steps WHERE memo_id = ?").all(id)).toEqual([]);
  });

  it("drops the audio of a live notified memo in the same pass and keeps its rows", async () => {
    const { store, audio, purger } = setup();
    const { id } = seedMemo(store, "notified");
    await audio.put({ id, index: 0, bytes });
    expect(await purger.sweep()).toEqual([]);
    expect(audio.files.size).toBe(0);
    expect(store.getMemo(id)).not.toBeNull();
  });

  it("does not purge a restored memo", async () => {
    const { store, clock, audio, purger, deletedMemo } = setup();
    const id = await deletedMemo();
    clock.advance(PURGE_AFTER_MS - 1_000);
    store.restore(id);
    clock.advance(PURGE_AFTER_MS);
    expect(await purger.sweep()).toEqual([]);
    expect(store.getMemo(id)).not.toBeNull();
    // Restored, it is a live notified memo: the retention pass of the same sweep takes its audio, not the purge.
    expect(audio.files.size).toBe(0);
  });

  it("leaves the rows when removing the files fails, retries next pass and goes on with the others", async () => {
    const { store, clock, audio, purger, deletedMemo } = setup();
    const broken = await deletedMemo();
    const fine = await deletedMemo();
    const remove = audio.remove;
    audio.remove = async (id) => {
      if (id === broken) throw new Error("disk gone");
      return remove(id);
    };
    clock.advance(PURGE_AFTER_MS);
    const { result, lines } = await captureLogs(() => purger.sweep());
    expect(result).toEqual([fine]);
    expect(lines.some((l) => l["event"] === "memo.purge_failed" && l["memo_id"] === broken)).toBe(
      true,
    );
    expect(store.getMemo(broken)).not.toBeNull();

    audio.remove = remove;
    expect(await purger.sweep()).toEqual([broken]);
    expect(store.getMemo(broken)).toBeNull();
  });

  it("runs one pass at a time", async () => {
    const { clock, purger, deletedMemo } = setup();
    const id = await deletedMemo();
    clock.advance(PURGE_AFTER_MS);
    const [a, b] = await Promise.all([purger.sweep(), purger.sweep()]);
    expect([a, b]).toEqual([[id], [id]]);
  });
});

describe("a pass that cannot list", () => {
  it("rejects sweep() and the timer logs memo.sweep_failed, then keeps ticking", async () => {
    const { store, clock, audio, speechCache, timer } = setup();
    let calls = 0;
    const failing = {
      ...store,
      listPurgeable: (): string[] => {
        calls++;
        throw new Error("db locked");
      },
    };
    const purger = createPurger({
      store: failing,
      audio,
      speechCache,
      assets: fakeAssetStore(),
      retention: createAudioRetention({ store: failing, audio, clock }),
      clock,
      timer,
    });
    await expect(purger.sweep()).rejects.toThrow("db locked");

    const { lines } = await captureLogs(async () => {
      purger.start();
      await purger.idle();
      timer.fire();
      await purger.idle();
      timer.fire();
      await purger.idle();
      purger.stop();
    });
    const failed = lines.filter((l) => l["event"] === "memo.sweep_failed");
    expect(failed.length).toBeGreaterThanOrEqual(2);
    expect(failed[0]).toMatchObject({ error: "Error: db locked" });
    expect(calls).toBeGreaterThanOrEqual(3);
  });
});

describe("start and stop", () => {
  it("sweeps on start and on every interval until stopped", async () => {
    const { store, clock, timer, purger, deletedMemo } = setup();
    const early = await deletedMemo();
    clock.advance(PURGE_AFTER_MS);
    purger.start();
    purger.start();
    await purger.idle();
    expect(store.getMemo(early)).toBeNull();

    const late = await deletedMemo();
    clock.advance(PURGE_AFTER_MS);
    timer.fire();
    await purger.idle();
    expect(store.getMemo(late)).toBeNull();

    purger.stop();
    const after = await deletedMemo();
    clock.advance(PURGE_AFTER_MS);
    timer.fire();
    await purger.idle();
    expect(store.getMemo(after)).not.toBeNull();
  });
});

describe("retention", () => {
  const DAY = 24 * 60 * 60 * 1000;

  function retentionSetup() {
    const ctx = setup();
    const { store, db, clock, audio, speechCache, assets } = ctx;
    // Far enough from the epoch that every age below is a real date.
    clock.advance(100 * DAY);
    /** A memo with files, created `days` ago, optionally in a thread, starred or in another state. */
    const aged = async (params: {
      days: number;
      thread?: string;
      state?: MemoState;
      favorite?: boolean;
    }) => {
      const { id } = seedMemo(store, "transcribed");
      if (params.thread) {
        store.markStepStarted({ id, step: "act" });
        store.completeStep({
          id,
          step: "act",
          from: "transcribed",
          to: "acted",
          patch: { thread: { id: params.thread, kind: "hermes", title: "title" } },
        });
        transition(store, { id, from: "acted", to: "notified" });
      } else {
        transition(store, { id, from: "transcribed", to: "acted" });
        transition(store, { id, from: "acted", to: "notified" });
      }
      if (params.state === "failed") markFailed(store, { id, step: "act", error: "x" });
      if (params.state === "needs_route") {
        transition(store, { id, from: "notified", to: "needs_route" });
      }
      if (params.favorite) store.setFlags({ id, favorite: true });
      const createdAt = new Date(clock.now().getTime() - params.days * DAY).toISOString();
      db.query("UPDATE memos SET created_at = ? WHERE id = ?").run(createdAt, id);
      await speechCache.put({ memoId: id, text: "hi", bytes });
      await assets.put({ memoId: id, assetId: `a-${id}`, bytes });
      await audio.putCombined({ id, bytes });
      return id;
    };
    return { ...ctx, aged };
  }

  it("removes a 31-day memo with its audio, speech, assets and rows, and logs memo.expired", async () => {
    const { store, purger, aged, audio, speechCache, assets } = retentionSetup();
    const old = await aged({ days: 31 });
    const { result, lines } = await captureLogs(() => purger.sweep());
    expect(result).toEqual([old]);
    expect(lines.filter((l) => l["event"] === "memo.expired")).toEqual([
      expect.objectContaining({ memo_id: old }),
    ]);
    expect(store.getMemo(old)).toBeNull();
    expect(audio.combined.size).toBe(0);
    expect(speechCache.entries.size).toBe(0);
    expect(assets.files.size).toBe(0);
  });

  it("keeps a 29-day memo and a favorite", async () => {
    const { store, purger, aged } = retentionSetup();
    const young = await aged({ days: 29 });
    const starred = await aged({ days: 90, favorite: true });
    expect(await purger.sweep()).toEqual([]);
    expect(store.getMemo(young)).not.toBeNull();
    expect(store.getMemo(starred)).not.toBeNull();
  });

  it("keeps an old turn of a thread that has a favorite turn", async () => {
    const { store, purger, aged } = retentionSetup();
    const first = await aged({ days: 60, thread: "starred" });
    const second = await aged({ days: 50, thread: "starred", favorite: true });
    expect(await purger.sweep()).toEqual([]);
    expect(store.getMemo(first)).not.toBeNull();
    expect(store.getMemo(second)).not.toBeNull();
  });

  it("keeps an old turn of a thread whose newest turn is 5 days old, and expires a thread that is old throughout", async () => {
    const { store, purger, aged } = retentionSetup();
    const first = await aged({ days: 60, thread: "active" });
    const latest = await aged({ days: 5, thread: "active" });
    const oldA = await aged({ days: 60, thread: "dead" });
    const oldB = await aged({ days: 45, thread: "dead" });
    expect((await purger.sweep()).sort()).toEqual([oldA, oldB].sort());
    expect(store.getMemo(first)).not.toBeNull();
    expect(store.getMemo(latest)).not.toBeNull();
  });

  it("expires an archived and a failed memo, not one still in the pipeline", async () => {
    const { store, purger, aged, db } = retentionSetup();
    const archived = await aged({ days: 40 });
    store.setFlags({ id: archived, archived: true });
    const failed = await aged({ days: 40, state: "failed" });
    const running = seedMemo(store, "transcribed").id;
    db.query("UPDATE memos SET created_at = ? WHERE id = ?").run(
      "2026-01-01T00:00:00.000Z",
      running,
    );
    expect((await purger.sweep()).sort()).toEqual([archived, failed].sort());
    expect(store.getMemo(running)).not.toBeNull();
  });

  it("is a no-op on the second sweep", async () => {
    const { purger, aged } = retentionSetup();
    const old = await aged({ days: 31 });
    expect(await purger.sweep()).toEqual([old]);
    const { result, lines } = await captureLogs(() => purger.sweep());
    expect(result).toEqual([]);
    expect(lines.filter((l) => l["event"] === "memo.expired")).toEqual([]);
  });

  it("measures the cutoff from MEMO_RETENTION_MS", async () => {
    const { store, clock, db, purger, aged } = retentionSetup();
    const id = await aged({ days: 31 });
    db.query("UPDATE memos SET created_at = ? WHERE id = ?").run(
      new Date(clock.now().getTime() - MEMO_RETENTION_MS + 1_000).toISOString(),
      id,
    );
    expect(await purger.sweep()).toEqual([]);
    expect(store.getMemo(id)).not.toBeNull();
  });
});
