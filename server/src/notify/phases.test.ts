import { describe, expect, it } from "bun:test";
import { createSqliteDeviceStore } from "../adapters/sqlite-devices.js";
import { createMemoEvents, memoEvent } from "../memo/events.js";
import type { Memo, Step } from "../memo/memo.js";
import {
  captureLogs,
  deferred,
  markFailed,
  seedMemo,
  testStore,
  transition,
} from "../memo/test-support.js";
import { createReplyProgress } from "../memo/progress.js";
import type { ToolStep } from "../memo/step-label.js";
import { fakeNotifier } from "../ports/fakes.js";
import { bindPhaseUpdates } from "./phases.js";

function setup(options: { withToken?: boolean } = {}) {
  const { db, clock, store } = testStore();
  const devices = createSqliteDeviceStore({ db, clock });
  const events = createMemoEvents();
  const notifier = fakeNotifier();
  const memo = seedMemo(store, "received");
  if (options.withToken ?? true) devices.setActivityToken({ memoId: memo.id, token: "aa11" });
  const binding = bindPhaseUpdates({ events, store, devices, notifier });
  const emit = (to: Memo["state"], step: Step | null = null) => {
    const current = store.getMemo(memo.id) as Memo;
    transition(store, { id: memo.id, from: current.state, to });
    events.publish(memoEvent({ memo: store.getMemo(memo.id) as Memo, step, clock }));
  };
  return { store, devices, events, notifier, memo, binding, emit };
}

describe("bindPhaseUpdates", () => {
  it("sends the memo's current state for a state change", async () => {
    const { notifier, binding, emit } = setup();
    emit("transcribed", "transcribe");
    await binding.idle();
    expect(notifier.phaseCalls.map((c) => c.memo.state)).toEqual(["transcribed"]);
  });

  it("sends no update for a flag change", async () => {
    const { notifier, binding, events, store, memo, emit } = setup();
    emit("transcribed", "transcribe");
    await binding.idle();
    notifier.phaseCalls.length = 0;
    const clock = { now: () => new Date() };
    events.publish(
      memoEvent({ memo: store.getMemo(memo.id) as Memo, step: null, clock, flagChange: true }),
    );
    await binding.idle();
    expect(notifier.phaseCalls).toEqual([]);
  });

  it("skips memos without an activity token", async () => {
    const { notifier, binding, emit } = setup({ withToken: false });
    emit("transcribed", "transcribe");
    await binding.idle();
    expect(notifier.phaseCalls).toEqual([]);
  });

  it("skips receiving and notified", async () => {
    const { notifier, binding, events, store, memo, emit } = setup();
    const clock = { now: () => new Date() };
    events.publish(memoEvent({ memo: { ...memo, state: "receiving" }, step: null, clock }));
    emit("transcribed");
    emit("acted");
    await binding.idle();
    notifier.phaseCalls.length = 0;

    emit("notified", "notify");
    await binding.idle();
    expect(notifier.phaseCalls).toEqual([]);
    expect(store.getMemo(memo.id)?.state).toBe("notified");
  });

  it("sends a legacy needs_route state and failed states", async () => {
    const { notifier, store, events, memo, binding, emit } = setup();
    const clock = { now: () => new Date() };
    emit("transcribed");
    transition(store, { id: memo.id, from: "transcribed", to: "needs_route" });
    events.publish(memoEvent({ memo: store.getMemo(memo.id) as Memo, step: "act", clock }));
    await binding.idle();
    markFailed(store, { id: memo.id, step: "act", error: "nope" });
    events.publish(memoEvent({ memo: store.getMemo(memo.id) as Memo, step: "act", clock }));
    await binding.idle();
    expect(notifier.phaseCalls.map((c) => c.memo.state)).toEqual([
      "transcribed",
      "needs_route",
      "failed",
    ]);
  });

  it("serialises sends per memo and lets the latest state win", async () => {
    const { notifier, binding, emit } = setup();
    const gate = deferred();
    let running = 0;
    let maxRunning = 0;
    const phase = notifier.phase;
    notifier.phase = async (params) => {
      running++;
      maxRunning = Math.max(maxRunning, running);
      if (notifier.phaseCalls.length === 0) await gate.promise;
      await phase(params);
      running--;
    };

    emit("transcribed");
    emit("acted");
    gate.resolve();
    await binding.idle();

    expect(maxRunning).toBe(1);
    // The first send was already underway; the queued change collapses into one send of the latest state.
    expect(notifier.phaseCalls.map((c) => c.memo.state)).toEqual(["transcribed", "acted"]);
  });

  it("logs and survives a throwing notifier, then keeps sending", async () => {
    const { notifier, binding, emit } = setup();
    let first = true;
    const phase = notifier.phase;
    notifier.phase = async (params) => {
      if (first) {
        first = false;
        throw new Error("boom");
      }
      await phase(params);
    };
    const { lines } = await captureLogs(async () => {
      emit("transcribed");
      await binding.idle();
      emit("acted");
      await binding.idle();
    });
    expect(lines.map((l) => l["event"])).toContain("notify.phase_failed");
    expect(notifier.phaseCalls.map((c) => c.memo.state)).toEqual(["acted"]);
  });

  it("stops listening after stop()", async () => {
    const { notifier, binding, emit } = setup();
    binding.stop();
    emit("transcribed");
    await binding.idle();
    expect(notifier.phaseCalls).toEqual([]);
  });
});

describe("bindPhaseUpdates step titles", () => {
  const INTERVAL = 30;
  const wait = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

  function stepSetup() {
    const base = setup();
    const progress = createReplyProgress();
    base.binding.stop();
    const binding = bindPhaseUpdates({
      events: base.events,
      store: base.store,
      devices: base.devices,
      notifier: base.notifier,
      progress,
      stepIntervalMs: INTERVAL,
    });
    const turn = progress.begin(base.memo.id);
    let n = 0;
    const step = (title: string, extra: Partial<ToolStep> = {}) =>
      turn.onProgress({
        type: "step",
        step: { step: ++n, tool: "terminal", state: "started", title, ...extra },
      });
    return { ...base, binding, step };
  }

  it("sends the title of a started tool step once, never the same title again", async () => {
    const { notifier, binding, emit, step } = stepSetup();
    emit("transcribed", "transcribe");
    await binding.idle();
    notifier.phaseCalls.length = 0;

    await wait(INTERVAL + 5);
    step("Web search");
    await binding.idle();
    step("Web search");
    await binding.idle();
    await wait(INTERVAL + 5);

    expect(notifier.phaseCalls.map((c) => c.stepTitle)).toEqual(["Web search"]);
    binding.stop();
  });

  it("holds titles inside the window and sends only the latest", async () => {
    const { notifier, binding, emit, step } = stepSetup();
    emit("transcribed", "transcribe");
    await binding.idle();
    notifier.phaseCalls.length = 0;

    step("Read page");
    step("Web search");
    step("Skill");
    await binding.idle();
    expect(notifier.phaseCalls).toEqual([]);
    await wait(INTERVAL * 2);
    await binding.idle();

    expect(notifier.phaseCalls.map((c) => c.stepTitle)).toEqual(["Skill"]);
    binding.stop();
  });

  it("ignores commentary, finished steps and memos without an activity token", async () => {
    const { notifier, binding, emit, step, devices, memo } = stepSetup();
    emit("transcribed", "transcribe");
    await binding.idle();
    notifier.phaseCalls.length = 0;
    await wait(INTERVAL + 5);

    step("I will look this up first", { tool: "commentary", state: "done" });
    step("Web search", { state: "done" });
    devices.clearActivityToken(memo.id);
    step("Web search");
    await binding.idle();
    await wait(INTERVAL + 5);

    expect(notifier.phaseCalls).toEqual([]);
    binding.stop();
  });

  it("drops the pending title when the memo moves on", async () => {
    const { notifier, binding, emit, step } = stepSetup();
    emit("transcribed", "transcribe");
    await binding.idle();
    notifier.phaseCalls.length = 0;

    step("Web search");
    emit("acted", "act");
    await binding.idle();
    await wait(INTERVAL * 2);

    expect(notifier.phaseCalls.map((c) => [c.memo.state, c.stepTitle])).toEqual([
      ["acted", undefined],
    ]);
    binding.stop();
  });

  it("sends no title after stop()", async () => {
    const { notifier, binding, emit, step } = stepSetup();
    emit("transcribed", "transcribe");
    await binding.idle();
    notifier.phaseCalls.length = 0;

    step("Web search");
    binding.stop();
    await wait(INTERVAL * 2);

    expect(notifier.phaseCalls).toEqual([]);
  });
});
