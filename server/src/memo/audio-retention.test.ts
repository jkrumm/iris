import { describe, expect, it } from "bun:test";
import { createAudioRetention } from "./audio-retention.js";
import { createMemoEvents } from "./events.js";
import { FAILED_AUDIO_KEPT_MS } from "./memo.js";
import { createRunner, type StepHandler } from "./runner.js";
import { captureLogs, fakeAudio, markFailed, seedMemo, testStore } from "./test-support.js";

const DAY_MS = 24 * 60 * 60 * 1000;
const bytes = new Uint8Array([1, 2, 3, 4]);

function setup() {
  const ctx = testStore();
  const audio = fakeAudio();
  const retention = createAudioRetention({ store: ctx.store, audio, clock: ctx.clock });
  const withAudio = async (id: string) => {
    await audio.put({ id, index: 0, bytes });
    await audio.putCombined({ id, bytes });
    return id;
  };
  return { ...ctx, audio, retention, withAudio };
}

describe("pipeline", () => {
  it("a memo that reaches notified has no audio afterwards, its rows stay", async () => {
    const { store, clock, audio, retention, withAudio } = setup();
    const handlers: Record<"transcribe" | "act" | "summarize" | "notify", StepHandler> = {
      transcribe: async () => ({}),
      act: async () => ({}),
      summarize: async () => ({}),
      notify: async () => ({}),
    };
    const runner = createRunner({
      store,
      handlers,
      events: createMemoEvents(),
      clock,
      onNotified: (id) => retention.release(id),
    });
    const id = await withAudio(seedMemo(store, "received").id);

    await runner.drive(id);
    await runner.idle();

    expect(store.getMemo(id)?.state).toBe("notified");
    expect(audio.files.size).toBe(0);
    expect(audio.combined.size).toBe(0);
  });

  it("a failed memo keeps its audio for a retry, and a retry that notifies drops it", async () => {
    const { store, clock, audio, retention, withAudio } = setup();
    let fail = true;
    const handlers: Record<"transcribe" | "act" | "summarize" | "notify", StepHandler> = {
      transcribe: async () => ({}),
      act: async () => ({}),
      summarize: async () => ({}),
      notify: async () => {
        if (fail) throw new Error("push down");
        return {};
      },
    };
    const runner = createRunner({
      store,
      handlers,
      events: createMemoEvents(),
      clock,
      onNotified: (id) => retention.release(id),
    });
    const id = await withAudio(seedMemo(store, "received").id);

    await runner.drive(id);
    expect(store.getMemo(id)?.state).toBe("failed");
    expect(audio.files.size).toBe(1);

    fail = false;
    await runner.retry({ id, from: "notify" });
    await runner.idle();
    expect(store.getMemo(id)?.state).toBe("notified");
    expect(audio.files.size).toBe(0);
  });
});

describe("sweep", () => {
  it("removes the audio of notified memos and of memos failed 7 days ago, nothing else", async () => {
    const { store, clock, audio, retention, withAudio } = setup();
    const notified = await withAudio(seedMemo(store, "notified").id);
    const failedOld = await withAudio(seedMemo(store, "transcribed").id);
    markFailed(store, { id: failedOld, step: "act", error: "x" });
    clock.advance(FAILED_AUDIO_KEPT_MS - DAY_MS);
    const failedYoung = await withAudio(seedMemo(store, "transcribed").id);
    markFailed(store, { id: failedYoung, step: "act", error: "x" });
    const receiving = await withAudio(seedMemo(store, "receiving").id);
    const deleted = await withAudio(seedMemo(store, "notified").id);
    store.markDeleted({ id: deleted, at: clock.now().toISOString() });
    const orphan = await withAudio(crypto.randomUUID());
    clock.advance(DAY_MS);

    const { result, lines } = await captureLogs(() => retention.sweep());

    expect(result).toEqual({ memos: 2, bytes: 16 });
    expect(lines.filter((l) => l["event"] === "memo.audio_swept")).toEqual([
      expect.objectContaining({ memos: 2, bytes: 16 }),
    ]);
    expect(await audio.ids()).toEqual(
      expect.arrayContaining([failedYoung, receiving, deleted, orphan]),
    );
    expect(await audio.has(notified)).toBe(false);
    expect(await audio.has(failedOld)).toBe(false);
    expect(await audio.ids()).toHaveLength(4);
    expect(store.getMemo(notified)).not.toBeNull();
  });

  it("keeps a failed memo's audio on day 6 and removes it on day 7", async () => {
    const { store, clock, retention, withAudio, audio } = setup();
    const id = await withAudio(seedMemo(store, "transcribed").id);
    markFailed(store, { id, step: "act", error: "x" });
    clock.advance(FAILED_AUDIO_KEPT_MS - 1);
    await retention.sweep();
    expect(await audio.has(id)).toBe(true);
    clock.advance(1);
    await retention.sweep();
    expect(await audio.has(id)).toBe(false);
  });

  it("logs nothing when nothing was removed", async () => {
    const { retention } = setup();
    const { result, lines } = await captureLogs(() => retention.sweep());
    expect(result).toEqual({ memos: 0, bytes: 0 });
    expect(lines).toEqual([]);
  });
});

describe("release", () => {
  it("logs a removal that fails and does not throw", async () => {
    const { store, clock } = setup();
    const audio = fakeAudio();
    audio.remove = async () => {
      throw new Error("disk");
    };
    const retention = createAudioRetention({ store, audio, clock });
    const { lines } = await captureLogs(() => retention.release(crypto.randomUUID()));
    expect(lines.map((l) => l["event"])).toEqual(["memo.audio_release_failed"]);
  });
});
