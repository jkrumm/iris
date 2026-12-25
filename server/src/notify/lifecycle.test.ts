import { describe, expect, it } from "bun:test";
import { createSqliteAskStore } from "../adapters/sqlite-asks.js";
import { createSqliteDeviceStore } from "../adapters/sqlite-devices.js";
import { createAskService } from "../ask/service.js";
import { createMemoEvents, memoEvent } from "../memo/events.js";
import type { Memo } from "../memo/memo.js";
import { deferred, seedMemo, testStore, transition } from "../memo/test-support.js";
import { fakeNotifier } from "../ports/fakes.js";
import { createAskPushes } from "./asks.js";
import { createNotifyLifecycle } from "./lifecycle.js";
import { bindPhaseUpdates } from "./phases.js";

function setup(options: { closeTransport?: () => Promise<void> } = {}) {
  const { db, clock, store } = testStore();
  const devices = createSqliteDeviceStore({ db, clock });
  const events = createMemoEvents();
  const memo = seedMemo(store, "received");
  devices.setActivityToken({ memoId: memo.id, token: "aa11" });

  // A notifier whose phase push stays in flight until the test releases it.
  const push = deferred();
  const notifier = { ...fakeNotifier(), phase: () => push.promise };
  const phases = bindPhaseUpdates({ events, store, devices, notifier });
  const asks = createAskService({ store: createSqliteAskStore({ db }), devices, clock });
  const askPushes = createAskPushes({ asks, notifier, clock });
  const lifecycle = createNotifyLifecycle({ phases, asks: askPushes, ...options });
  const emit = () => {
    transition(store, { id: memo.id, from: "received", to: "transcribed" });
    events.publish(memoEvent({ memo: store.getMemo(memo.id) as Memo, step: "transcribe", clock }));
  };
  const ask = (key: string) =>
    asks.create({
      caller: "agent",
      key,
      input: { from: "builder", question: "Deploy?", text: "required" },
    });
  return { lifecycle, push, emit, ask, notifier };
}

const settled = (promise: Promise<unknown>) =>
  Promise.race([promise.then(() => true), new Promise<false>((r) => setTimeout(r, 20, false))]);

describe("notify lifecycle", () => {
  it("idle waits for an in-flight phase push", async () => {
    const { lifecycle, push, emit } = setup();
    emit();

    const idle = lifecycle.idle();
    expect(await settled(idle)).toBe(false);

    push.resolve();
    expect(await settled(idle)).toBe(true);
  });

  it("stop ends the subscription: later events start no push", async () => {
    const { lifecycle, push, emit } = setup();
    lifecycle.stop();
    emit();
    expect(await settled(lifecycle.idle())).toBe(true);
    push.resolve();
  });

  it("stopReminders keeps pushing a new ask; stop ends it", async () => {
    const { lifecycle, ask, notifier } = setup();
    lifecycle.stopReminders();
    ask("a");
    expect(notifier.askAlerts).toHaveLength(1);

    lifecycle.stop();
    ask("b");
    expect(notifier.askAlerts).toHaveLength(1);
  });

  it("close closes the transport once, and tolerates having none", async () => {
    let closed = 0;
    const { lifecycle } = setup({
      closeTransport: async () => {
        closed++;
      },
    });
    await lifecycle.close();
    await lifecycle.close();
    expect(closed).toBe(1);

    await setup().lifecycle.close();
  });
});
