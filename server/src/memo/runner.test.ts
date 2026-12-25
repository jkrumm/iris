import { describe, expect, it } from "bun:test";
import { SpanKind, SpanStatusCode } from "basalt-server/telemetry";
import { until } from "basalt-server/test";
import { recorded } from "../telemetry/test-support.js";
import { MemoError } from "./errors.js";
import { createMemoEvents, type MemoEvent } from "./events.js";
import type { HandlerStep } from "./memo.js";
import { createAgwClient } from "../adapters/agw-client.js";
import { createAgwSummarizer } from "../adapters/agw.js";
import { TransientError } from "../ports/transient.js";
import { createRunner, RETRY_DELAYS_MS, type StepHandler } from "./runner.js";
import {
  captureLogs,
  deferred,
  legacyParkedMemo,
  markFailed,
  seedMemo,
  testStore,
  transition,
} from "./test-support.js";

const STEPS: HandlerStep[] = ["transcribe", "act", "summarize", "notify"];

function setup(overrides: Partial<Record<HandlerStep, StepHandler>> = {}) {
  const { store, clock } = testStore();
  const events = createMemoEvents();
  const emitted: MemoEvent[] = [];
  events.subscribe((e) => emitted.push(e));
  const calls: HandlerStep[] = [];
  const handlers: Partial<Record<HandlerStep, StepHandler>> = {};
  for (const step of STEPS) {
    handlers[step] =
      overrides[step] ??
      (async () => {
        calls.push(step);
        return {};
      });
  }
  const runner = createRunner({ store, handlers, events, clock });
  return { store, clock, events, emitted, calls, handlers, runner };
}

describe("drive", () => {
  it("records the memo pass as an internal span: a background pass, not an inbound request", async () => {
    const { store, runner } = setup();
    const { id } = seedMemo(store, "received");
    const { spans } = await recorded(() => runner.drive(id));
    expect(spans.find((s) => s.name === "memo")?.kind).toBe(SpanKind.INTERNAL);
  });

  it("marks the root span errored and logs one step.failed when a required step fails", async () => {
    const { store, runner } = setup({
      act: async () => {
        throw new Error("hermes down");
      },
    });
    const { id } = seedMemo(store, "received");
    const { spans, logs } = await recorded(() => runner.drive(id));

    expect(spans.find((s) => s.name === "memo")?.status.code).toBe(SpanStatusCode.ERROR);
    const failed = logs.filter((l) => l.body === "step.failed");
    expect(failed.map((l) => [l.attributes["memo_id"], l.attributes["step"]])).toEqual([
      [id, "act"],
    ]);
  });

  it("leaves the root span Ok when an optional step is skipped", async () => {
    const { store, runner } = setup({
      summarize: async () => {
        throw new Error("triage down");
      },
    });
    const { id } = seedMemo(store, "received");
    const { spans, logs } = await recorded(() => runner.drive(id));

    expect(store.getMemo(id)?.state).toBe("notified");
    expect(spans.find((s) => s.name === "memo")?.status.code).toBe(SpanStatusCode.OK);
    expect(logs.filter((l) => l.body === "step.failed")).toEqual([]);
  });

  it("runs a received memo to notified, recording the timeline and an event per step", async () => {
    const { store, runner, calls, emitted } = setup({
      transcribe: async () => ({ usage: { seconds: 12 }, costUsd: 0.02 }),
    });
    const { id } = seedMemo(store, "received");
    await runner.drive(id);

    expect(store.getMemo(id)?.state).toBe("notified");
    expect(calls).toEqual(["act", "summarize", "notify"]);
    const steps = store.listStepRecords(id);
    expect(steps.map((s) => [s.step, s.status])).toEqual([
      ["transcribe", "done"],
      ["act", "done"],
      ["summarize", "done"],
      ["notify", "done"],
    ]);
    expect(steps[0]).toMatchObject({ usage: { seconds: 12 }, costUsd: 0.02 });
    expect(emitted.map((e) => [e.step, e.state])).toEqual([
      ["transcribe", "transcribed"],
      ["act", "acted"],
      ["summarize", "summarized"],
      ["notify", "notified"],
    ]);
  });

  it("does nothing for a receiving memo, an unknown id, or a finished memo", async () => {
    const { store, runner, calls } = setup();
    await runner.drive(seedMemo(store, "receiving").id);
    await runner.drive("unknown");
    await runner.drive(seedMemo(store, "notified").id);
    expect(calls).toEqual([]);
  });

  it("fails the memo at the throwing step and stops", async () => {
    const { store, runner, calls, emitted } = setup({
      act: async () => {
        throw new Error("hermes down");
      },
    });
    const { id } = seedMemo(store, "received");
    await runner.drive(id);

    expect(store.getMemo(id)).toMatchObject({
      state: "failed",
      failedStep: "act",
      error: "hermes down",
    });
    expect(calls).toEqual(["transcribe"]);
    expect(store.listStepRecords(id).at(-1)).toMatchObject({
      step: "act",
      status: "failed",
      error: "hermes down",
    });
    expect(emitted.at(-1)).toMatchObject({ state: "failed", step: "act", failedStep: "act" });
  });

  it("parks without error when the next step has no handler", async () => {
    const { store, clock, events } = setup();
    const runner = createRunner({
      store,
      handlers: { transcribe: async () => ({}) },
      events,
      clock,
    });
    const { id } = seedMemo(store, "received");
    await runner.drive(id);
    expect(store.getMemo(id)?.state).toBe("transcribed");
    await runner.drive(id);
    expect(store.getMemo(id)?.state).toBe("transcribed");
  });

  it("is single-flight: concurrent drives share one run and run each handler once", async () => {
    const gate = deferred();
    let transcribed = 0;
    const { store, runner, calls } = setup({
      transcribe: async () => {
        transcribed++;
        await gate.promise;
        return {};
      },
    });
    const { id } = seedMemo(store, "received");
    const first = runner.drive(id);
    const second = runner.drive(id);
    expect(second).toBe(first);
    gate.resolve();
    await Promise.all([first, second]);

    expect(transcribed).toBe(1);
    expect(calls).toEqual(["act", "summarize", "notify"]);
    expect(store.getMemo(id)?.state).toBe("notified");
  });

  it("starts a fresh run once the previous one has settled", async () => {
    const { store, runner, calls } = setup();
    const { id } = seedMemo(store, "received");
    await runner.drive(id);
    await runner.drive(id);
    expect(calls).toEqual(["transcribe", "act", "summarize", "notify"]);
  });
});

describe("driveAll", () => {
  it("resumes memos left mid-pipeline, re-running the step that was running at the crash", async () => {
    const { store, runner, calls } = setup();
    const received = seedMemo(store, "received");
    const crashed = seedMemo(store, "transcribed");
    store.markStepStarted({ id: crashed.id, step: "act" });
    const done = seedMemo(store, "notified");
    const uploading = seedMemo(store, "receiving");

    await runner.driveAll();

    expect(store.getMemo(received.id)?.state).toBe("notified");
    expect(store.getMemo(crashed.id)?.state).toBe("notified");
    expect(store.getMemo(done.id)?.state).toBe("notified");
    expect(store.getMemo(uploading.id)?.state).toBe("receiving");
    expect(calls.filter((s) => s === "act")).toHaveLength(2);
    expect(store.listStepRecords(crashed.id).find((s) => s.step === "act")?.status).toBe("done");
    expect(calls.filter((s) => s === "transcribe")).toHaveLength(1);
  });

  it("skips receiving, notified, failed and needs_route memos", async () => {
    const { store, runner, calls } = setup();
    const receiving = seedMemo(store, "receiving");
    const notified = seedMemo(store, "notified");
    const failed = failedAt("act");
    await failed.runner.drive(failed.id);
    const parked = legacyParkedMemo(store);
    calls.length = 0;

    await runner.driveAll();

    expect(calls).toEqual([]);
    expect(store.getMemo(receiving.id)?.state).toBe("receiving");
    expect(store.getMemo(notified.id)?.state).toBe("notified");
    expect(failed.store.getMemo(failed.id)?.state).toBe("failed");
    expect(store.getMemo(parked)?.state).toBe("needs_route");
  });
});

function failedAt(failStep: HandlerStep) {
  let fail = true;
  const ctx = setup({
    [failStep]: async () => {
      if (fail) throw new Error("boom");
      return {};
    },
  });
  const { id } = seedMemo(ctx.store, "received");
  return { ...ctx, id, heal: () => (fail = false) };
}

function codeOf(fn: () => unknown) {
  try {
    fn();
  } catch (err) {
    return err instanceof MemoError ? err.code : "other";
  }
  return "none";
}

function failedOldAtRoute() {
  const ctx = setup();
  const { id } = seedMemo(ctx.store, "transcribed");
  ctx.store.markStepStarted({ id, step: "route" });
  markFailed(ctx.store, { id, step: "route", error: "old failure" });
  return { ...ctx, id };
}

describe("retry", () => {
  it("resets from the failed step, clears the error and completes", async () => {
    const { store, runner, id, heal, emitted } = failedAt("notify");
    await runner.drive(id);
    expect(store.getMemo(id)?.state).toBe("failed");

    heal();
    const reset = runner.retry({ id, from: "notify" });
    expect(reset).toMatchObject({ state: "summarized", failedStep: null, error: null });
    expect(emitted.at(-1)).toMatchObject({ state: "summarized", step: null });
    await runner.drive(id);

    expect(store.getMemo(id)?.state).toBe("notified");
    expect(store.listStepRecords(id).every((s) => s.status === "done")).toBe(true);
  });

  it("can rewind to an earlier step and re-runs everything from there", async () => {
    const { store, runner, id, heal, calls } = failedAt("act");
    await runner.drive(id);
    heal();
    calls.length = 0;
    runner.retry({ id, from: "transcribe" });
    await runner.drive(id);
    expect(store.getMemo(id)?.state).toBe("notified");
    // `act` is the overridden handler, which does not record itself.
    expect(calls).toEqual(["transcribe", "summarize", "notify"]);
  });

  it("rejects a retry that is not from a failed memo, or from a step outside the pipeline", async () => {
    const { store, runner, id } = failedAt("act");
    await runner.drive(id);

    expect(codeOf(() => runner.retry({ id, from: "ingest" }))).toBe("bad_request");
    expect(codeOf(() => runner.retry({ id, from: "route" }))).toBe("bad_request");
    expect(codeOf(() => runner.retry({ id, from: "summarize" }))).toBe("bad_request");
    expect(codeOf(() => runner.retry({ id, from: "notify" }))).toBe("bad_request");
    expect(codeOf(() => runner.retry({ id, from: "bogus" as never }))).toBe("bad_request");
    expect(codeOf(() => runner.retry({ id: "unknown", from: "act" }))).toBe("not_found");
    expect(codeOf(() => runner.retry({ id: seedMemo(store, "acted").id, from: "act" }))).toBe(
      "bad_state",
    );
    expect(codeOf(() => runner.retry({ id: seedMemo(store, "notified").id, from: "notify" }))).toBe(
      "bad_state",
    );
    expect(store.getMemo(id)?.state).toBe("failed");
  });

  it("rejects a retry from a step the mode does not have", async () => {
    const { store, runner } = setup();
    const { memo } = store.createMemo({
      id: crypto.randomUUID(),
      mode: "transcribe",
      device: "iphone",
      startedAt: "2026-01-01T00:00:00.000Z",
    });
    store.markReceived({ id: memo.id, segmentCount: 1 });
    store.markStepStarted({ id: memo.id, step: "transcribe" });
    markFailed(store, { id: memo.id, step: "transcribe", error: "boom" });
    expect(codeOf(() => runner.retry({ id: memo.id, from: "act" }))).toBe("bad_request");
  });

  it("still fails the memo when any other step fails", async () => {
    const { store, runner } = setup({
      notify: async () => {
        throw new Error("apns down");
      },
    });
    const { id } = seedMemo(store, "summarized");
    await runner.drive(id);
    expect(store.getMemo(id)).toMatchObject({ state: "failed", failedStep: "notify" });
  });

  describe("memos from before Hermes decided", () => {
    it("retries a failed(route) memo from act", async () => {
      const { store, runner, calls, id } = failedOldAtRoute();
      const reset = runner.retry({ id, from: "act" });
      expect(reset).toMatchObject({ state: "transcribed", failedStep: null, error: null });
      await runner.idle();
      expect(calls).toEqual(["act", "summarize", "notify"]);
      expect(store.getMemo(id)?.state).toBe("notified");
    });

    it("retries a failed(route) memo from transcribe, but not from notify", async () => {
      const { runner, id } = failedOldAtRoute();
      expect(codeOf(() => runner.retry({ id, from: "notify" }))).toBe("bad_request");
      expect(codeOf(() => runner.retry({ id, from: "route" }))).toBe("bad_request");
      expect(runner.retry({ id, from: "transcribe" })).toMatchObject({ state: "received" });
      await runner.idle();
    });
  });
});

describe("optional summarize", () => {
  it("skips a failed summarize: the step stays failed, the memo goes on to notify and ends notified", async () => {
    const { store, runner, calls, emitted } = setup({
      summarize: async () => {
        throw new Error("402 payment required");
      },
    });
    const { id } = seedMemo(store, "acted");
    await runner.drive(id);

    expect(store.getMemo(id)).toMatchObject({
      state: "notified",
      failedStep: null,
      error: null,
      summary: null,
    });
    expect(calls).toEqual(["notify"]);
    expect(store.listStepRecords(id).map((s) => [s.step, s.status])).toEqual([
      ["summarize", "failed"],
      ["notify", "done"],
    ]);
    expect(stepRecord(store, id, "summarize")).toMatchObject({
      error: "402 payment required",
      attempts: 1,
    });
    expect(emitted.map((e) => [e.step, e.state])).toEqual([
      ["summarize", "summarized"],
      ["notify", "notified"],
    ]);
  });

  it("logs runner.lost_skip, not step.skipped, when the memo left its state during the failed step", async () => {
    const gate = deferred();
    const { store, runner } = setup({
      summarize: async () => {
        await gate.promise;
        throw new Error("402");
      },
    });
    const { id } = seedMemo(store, "acted");
    const { lines } = await captureLogs(async () => {
      const driven = runner.drive(id);
      await Promise.resolve();
      await Promise.resolve();
      transition(store, { id, from: "acted", to: "summarized" });
      gate.resolve();
      await driven;
    });

    const events = lines.map((l) => l["event"]);
    expect(events).toContain("runner.lost_skip");
    expect(events).not.toContain("step.skipped");
    expect(store.getMemo(id)?.state).toBe("summarized");
    expect(stepRecord(store, id, "summarize")?.status).toBe("running");
  });

  it("still fails the memo when any other step fails", async () => {
    const { store, runner } = setup({
      notify: async () => {
        throw new Error("apns down");
      },
    });
    const { id } = seedMemo(store, "acted");
    await runner.drive(id);
    expect(store.getMemo(id)).toMatchObject({ state: "failed", failedStep: "notify" });
  });

  it("retries a skipped summarize on the notified memo: summarize then notify run again", async () => {
    let broken = true;
    const { store, runner, calls, emitted } = setup({
      summarize: async () => {
        if (broken) throw new Error("402");
        return { patch: { summary: { headline: "H", detail: "D", spoken: "S" } } };
      },
    });
    const { id } = seedMemo(store, "acted");
    await runner.drive(id);
    expect(store.getMemo(id)?.state).toBe("notified");

    broken = false;
    const reset = runner.retry({ id, from: "summarize" });
    expect(reset).toMatchObject({ state: "acted", summary: null });
    expect(emitted.at(-1)).toMatchObject({ state: "acted", step: null });
    await runner.idle();

    expect(store.getMemo(id)).toMatchObject({ state: "notified", summary: { headline: "H" } });
    expect(calls).toEqual(["notify", "notify"]);
    expect(store.listStepRecords(id).every((r) => r.status === "done")).toBe(true);
  });

  it("does not retry a notified memo whose summarize succeeded, or from another step", async () => {
    const { store, runner } = setup({
      summarize: async () => {
        throw new Error("402");
      },
    });
    const skipped = seedMemo(store, "acted").id;
    await runner.drive(skipped);
    expect(codeOf(() => runner.retry({ id: skipped, from: "notify" }))).toBe("bad_state");
    expect(codeOf(() => runner.retry({ id: skipped, from: "act" }))).toBe("bad_state");

    const healthy = setup({
      summarize: async () => ({ patch: { summary: { headline: "H", detail: "D", spoken: "S" } } }),
    });
    const ok = seedMemo(healthy.store, "acted").id;
    await healthy.runner.drive(ok);
    expect(codeOf(() => healthy.runner.retry({ id: ok, from: "summarize" }))).toBe("bad_state");
  });
});

describe("atomic completion", () => {
  it("applies the handler's patch together with the state change", async () => {
    const { store, runner } = setup({
      transcribe: async () => ({ patch: { transcript: "hi", audioSeconds: 4 }, costUsd: 0.1 }),
    });
    const { id } = seedMemo(store, "received");
    await runner.drive(id);
    expect(store.getMemo(id)).toMatchObject({ transcript: "hi", audioSeconds: 4 });
    expect(store.listStepRecords(id)[0]).toMatchObject({ status: "done", costUsd: 0.1 });
  });

  it("a lost compare-and-set leaves no done row and no patch", async () => {
    const gate = deferred();
    const started = deferred();
    const { store, runner } = setup({
      transcribe: async () => {
        started.resolve();
        await gate.promise;
        return { patch: { transcript: "late" }, usage: { n: 1 } };
      },
    });
    const { id } = seedMemo(store, "received");
    const running = runner.drive(id);
    await started.promise;
    // Another writer moves the memo while the handler is in flight.
    transition(store, { id, from: "received", to: "transcribed" });
    gate.resolve();
    await running;

    expect(store.getMemo(id)).toMatchObject({ transcript: null });
    expect(store.listStepRecords(id).find((s) => s.step === "transcribe")).toMatchObject({
      status: "running",
      usage: null,
    });
  });

  it("does not record a bookkeeping error as a step failure", async () => {
    const { store, clock, events, handlers } = setup();
    const broken = {
      ...store,
      completeStep() {
        throw new Error("disk full");
      },
    };
    const runner = createRunner({ store: broken, handlers, events, clock });
    const { id } = seedMemo(store, "received");

    const { lines } = await captureLogs(async () => {
      await expect(runner.drive(id)).rejects.toThrow("disk full");
    });
    expect(lines).toContainEqual(
      expect.objectContaining({
        event: "runner.bookkeeping_failed",
        memo_id: id,
        step: "transcribe",
        error: "disk full",
      }),
    );
    expect(store.getMemo(id)).toMatchObject({ state: "received", failedStep: null, error: null });
    expect(store.listStepRecords(id)[0]).toMatchObject({ step: "transcribe", status: "running" });
  });
});

describe("driveAll concurrency", () => {
  it("runs at most three memos at once and finishes them all", async () => {
    const gates = Array.from({ length: 5 }, () => deferred());
    let active = 0;
    let peak = 0;
    let started = 0;
    const { store, runner } = setup({
      transcribe: async () => {
        const gate = gates[started++];
        active++;
        peak = Math.max(peak, active);
        await gate?.promise;
        active--;
        return {};
      },
    });
    const ids = gates.map(() => seedMemo(store, "received").id);

    const all = runner.driveAll();
    await until(() => started === 3, "three transcribes started");
    gates[0]?.resolve();
    gates[1]?.resolve();
    await until(() => started === 5, "the two freed slots start the last two memos");
    for (const gate of gates) gate.resolve();
    await all;

    expect(peak).toBe(3);
    expect(ids.map((id) => store.getMemo(id)?.state)).toEqual(Array(5).fill("notified"));
  });

  it("frees the slot of a memo parked on a busy thread so an unrelated memo still runs", async () => {
    // Three slots, three memos waiting on one busy thread, one unrelated memo behind them.
    const busy = deferred();
    const ranUnrelated = deferred();
    const waiting: string[] = [];
    let unrelatedRan = false;
    const { store, runner } = setup({
      transcribe: async ({ memo, whileWaiting }) => {
        if (memo.device === "unrelated") {
          unrelatedRan = true;
          ranUnrelated.resolve();
          return {};
        }
        waiting.push(memo.id);
        await (whileWaiting ?? ((wait) => wait))(busy.promise);
        return {};
      },
    });
    const parked = Array.from({ length: 3 }, () => seedMemo(store, "received", "thread").id);
    const unrelated = seedMemo(store, "received", "unrelated").id;

    const all = runner.driveAll();
    await ranUnrelated.promise;
    expect(waiting).toHaveLength(3);
    expect(unrelatedRan).toBe(true);

    busy.resolve();
    await all;
    expect([...parked, unrelated].map((id) => store.getMemo(id)?.state)).toEqual(
      Array(4).fill("notified"),
    );
  });

  it("takes the slot back before a woken waiter goes on, keeping the bound of three", async () => {
    const busy = deferred();
    const release = deferred();
    let active = 0;
    let peak = 0;
    const { store, runner } = setup({
      transcribe: async ({ memo, whileWaiting }) => {
        if (memo.device === "waiter") await (whileWaiting ?? ((wait) => wait))(busy.promise);
        active++;
        peak = Math.max(peak, active);
        await release.promise;
        active--;
        return {};
      },
    });
    seedMemo(store, "received", "waiter");
    seedMemo(store, "received", "waiter");
    for (let i = 0; i < 4; i++) seedMemo(store, "received", "plain");

    const all = runner.driveAll();
    await until(() => active === 3, "three plain memos hold the slots behind the waiters");
    busy.resolve();
    await Bun.sleep(5);
    release.resolve();
    await all;
    expect(peak).toBe(3);
  });

  it("keeps the bound and returns every slot when the same memos are driven by two driveAll calls", async () => {
    const busy = deferred();
    const release = deferred();
    const gates: ReturnType<typeof deferred<void>>[] = [];
    let active = 0;
    let peak = 0;
    let phase: "first" | "second" = "first";
    let started = 0;
    const { store, runner } = setup({
      transcribe: async ({ memo, whileWaiting }) => {
        if (phase === "second") {
          started++;
          const gate = deferred();
          gates.push(gate);
          await gate.promise;
          return {};
        }
        if (memo.device === "waiter") await (whileWaiting ?? ((wait) => wait))(busy.promise);
        active++;
        peak = Math.max(peak, active);
        await release.promise;
        active--;
        return {};
      },
    });
    seedMemo(store, "received", "waiter");
    seedMemo(store, "received", "waiter");
    for (let i = 0; i < 4; i++) seedMemo(store, "received", "plain");

    const both = Promise.all([runner.driveAll(), runner.driveAll()]);
    await until(() => active === 3, "three plain memos hold the slots behind the waiters");
    busy.resolve();
    await Bun.sleep(5);
    release.resolve();
    await both;
    expect(peak).toBe(3);

    // Every slot came back, none twice: five new memos start exactly three at a time.
    phase = "second";
    for (let i = 0; i < 5; i++) seedMemo(store, "received", "plain");
    const next = runner.driveAll();
    await until(() => started === 3, "three of the five new memos start");
    for (const gate of gates) gate.resolve();
    await until(() => started === 5, "the two freed slots start the last two");
    for (const gate of gates) gate.resolve();
    await next;
  });

  it("keeps going when one memo's drive rejects", async () => {
    const { store, clock, events, handlers } = setup();
    const first = seedMemo(store, "received");
    const second = seedMemo(store, "received");
    const flaky = {
      ...store,
      completeStep(params: Parameters<typeof store.completeStep>[0]) {
        if (params.id === first.id) throw new Error("disk full");
        return store.completeStep(params);
      },
    };
    const runner = createRunner({ store: flaky, handlers, events, clock });
    await runner.driveAll();
    expect(store.getMemo(second.id)?.state).toBe("notified");
  });
});

describe("idle", () => {
  it("resolves immediately when nothing is in flight", async () => {
    const { runner } = setup();
    await runner.idle();
  });

  it("waits for every in-flight memo, including a rejected one, and never throws", async () => {
    const gate = deferred();
    let entered = false;
    const { store, clock, events, handlers } = setup({
      transcribe: async () => {
        entered = true;
        await gate.promise;
        return {};
      },
    });
    const broken = {
      ...store,
      completeStep(params: Parameters<typeof store.completeStep>[0]) {
        if (params.step === "act") throw new Error("disk full");
        return store.completeStep(params);
      },
    };
    const runner = createRunner({ store: broken, handlers, events, clock });
    const { id } = seedMemo(store, "received");
    runner.drive(id).catch(() => undefined);

    let idle = false;
    const waiting = runner.idle().then(() => (idle = true));
    await until(() => entered, "the drive is in flight");
    expect(idle).toBe(false);
    gate.resolve();
    await waiting;
    expect(idle).toBe(true);
    expect(store.getMemo(id)?.state).toBe("transcribed");
  });
});

describe("stop", () => {
  it("lets the running step complete but starts no further step", async () => {
    let runnerRef: { stop(): void } | undefined;
    const { store, clock, events, calls } = setup();
    const handlers = {
      transcribe: async () => {
        runnerRef?.stop();
        return { patch: { transcript: "t" } };
      },
      act: async () => {
        calls.push("act");
        return {};
      },
    };
    const runner = createRunner({ store, handlers, events, clock });
    runnerRef = runner;
    const { id } = seedMemo(store, "received");
    await runner.drive(id);

    expect(store.getMemo(id)).toMatchObject({ state: "transcribed", transcript: "t" });
    expect(store.listStepRecords(id).map((s) => [s.step, s.status])).toEqual([
      ["transcribe", "done"],
    ]);
    expect(calls).toEqual([]);
  });

  it("never starts queued driveAll memos or new drives after stop", async () => {
    const gates = Array.from({ length: 3 }, () => deferred());
    let started = 0;
    const { store, runner, calls } = setup({
      transcribe: async () => {
        await gates[started++]?.promise;
        return {};
      },
    });
    const ids = Array.from({ length: 5 }, () => seedMemo(store, "received").id);
    const all = runner.driveAll();
    await until(() => started === 3, "three transcribes started");

    runner.stop();
    for (const gate of gates) gate.resolve();
    await all;
    await runner.drive(ids[4] as string);

    expect(started).toBe(3);
    expect(calls).toEqual([]);
    expect(ids.map((id) => store.getMemo(id)?.state)).toEqual([
      "transcribed",
      "transcribed",
      "transcribed",
      "received",
      "received",
    ]);
  });

  it("idle resolves only after in-flight work and an in-progress driveAll", async () => {
    const gates = Array.from({ length: 4 }, () => deferred());
    let started = 0;
    const { store, runner } = setup({
      transcribe: async () => {
        await gates[started++]?.promise;
        return {};
      },
    });
    for (const _ of gates) seedMemo(store, "received");
    const all = runner.driveAll();
    await until(() => started === 3, "three of four memos start");

    let idle = false;
    const waiting = runner.idle().then(() => (idle = true));
    for (const gate of gates.slice(0, 3)) gate.resolve();
    await until(() => started === 4, "the freed slot starts the last memo");
    expect(idle).toBe(false);
    gates[3]?.resolve();
    await waiting;
    await all;
    expect(store.listNonTerminal()).toEqual([]);
  });
});

/** A handler that throws `failure` for its first `failures` calls, then succeeds. */
function failingTimes(failures: number, failure: Error) {
  const state = { calls: 0 };
  const handler: StepHandler = async () => {
    state.calls += 1;
    if (state.calls <= failures) throw failure;
    return {};
  };
  return { state, handler };
}

function setupRetry(step: HandlerStep, handler: StepHandler) {
  const { store, clock } = testStore();
  const events = createMemoEvents();
  const delays: number[] = [];
  const handlers: Partial<Record<HandlerStep, StepHandler>> = {};
  for (const name of STEPS) handlers[name] = async () => ({});
  handlers[step] = handler;
  const runner = createRunner({
    store,
    handlers,
    events,
    clock,
    sleep: async (ms) => {
      delays.push(ms);
    },
  });
  return { store, runner, delays };
}

const stepRecord = (store: ReturnType<typeof testStore>["store"], id: string, step: HandlerStep) =>
  store.listStepRecords(id).find((r) => r.step === step);

describe("automatic retries", () => {
  it("succeeds on the third try after two transient failures, backing off 2 s then 8 s", async () => {
    const { state, handler } = failingTimes(2, new TransientError("gateway 503", "after_send"));
    const { store, runner, delays } = setupRetry("transcribe", handler);
    const { id } = seedMemo(store, "received");
    const { lines } = await captureLogs(() => runner.drive(id));

    expect(store.getMemo(id)?.state).toBe("notified");
    expect(state.calls).toBe(3);
    expect(delays).toEqual([...RETRY_DELAYS_MS]);
    expect(stepRecord(store, id, "transcribe")).toMatchObject({
      status: "done",
      attempts: 3,
      error: null,
    });
    expect(stepRecord(store, id, "act")?.attempts).toBe(1);
    expect(lines.filter((l) => l["event"] === "step.retry")).toEqual([
      expect.objectContaining({
        memo_id: id,
        step: "transcribe",
        attempt: 2,
        delay_ms: 2000,
        error: "gateway 503",
      }),
      expect.objectContaining({ step: "transcribe", attempt: 3, delay_ms: 8000 }),
    ]);
  });

  it("fails after three transient failures, keeping the last error and attempts 3", async () => {
    const { state, handler } = failingTimes(99, new TransientError("gateway 503", "after_send"));
    const { store, runner, delays } = setupRetry("summarize", handler);
    const { id } = seedMemo(store, "acted");
    await runner.drive(id);

    expect(state.calls).toBe(3);
    expect(delays).toEqual([2000, 8000]);
    expect(store.getMemo(id)).toMatchObject({ state: "notified", failedStep: null, error: null });
    expect(stepRecord(store, id, "summarize")).toMatchObject({
      status: "failed",
      attempts: 3,
      error: "gateway 503",
    });
  });

  it("retries late work like the step, then writes it under the step's row", async () => {
    let calls = 0;
    const { store, runner, delays } = setupRetry("summarize", async () => ({
      late: [
        async () => {
          calls += 1;
          if (calls < 3) throw new TransientError("gateway 503", "after_send");
          return { patch: { transcriptGist: "gist" }, costUsd: 0.5 };
        },
      ],
    }));
    const { id } = seedMemo(store, "acted");
    await runner.drive(id);
    await runner.idle();

    expect(calls).toBe(3);
    expect(delays).toEqual([...RETRY_DELAYS_MS]);
    expect(store.getMemo(id)).toMatchObject({ state: "notified", transcriptGist: "gist" });
    expect(stepRecord(store, id, "summarize")).toMatchObject({ status: "done", costUsd: 0.5 });
  });

  it("marks the step failed when late work fails for good, and retries it on the notified memo", async () => {
    const { store, runner } = setupRetry("summarize", async () => ({
      late: [
        async () => {
          throw new Error("400 bad request");
        },
      ],
    }));
    const { id } = seedMemo(store, "acted");
    const { lines } = await captureLogs(async () => {
      await runner.drive(id);
      await runner.idle();
    });

    expect(store.getMemo(id)).toMatchObject({ state: "notified", failedStep: null });
    expect(stepRecord(store, id, "summarize")).toMatchObject({
      status: "failed",
      error: "400 bad request",
    });
    expect(lines.some((l) => l["event"] === "step.late_failed")).toBe(true);
    expect(runner.retry({ id, from: "summarize" }).state).toBe("acted");
    await runner.idle();
  });

  it("retries a notified memo whose late summary never landed", async () => {
    const { store, runner } = setupRetry("summarize", async () => ({}));
    const { id } = seedMemo(store, "acted");
    await runner.drive(id);
    expect(store.getMemo(id)).toMatchObject({ state: "notified", summary: null });
    expect(runner.retry({ id, from: "summarize" }).state).toBe("acted");
    await runner.idle();
  });

  it("drops late work whose step was re-run meanwhile", async () => {
    const gate = deferred();
    let first = true;
    const { store, runner } = setupRetry("summarize", async () => {
      const mine = first;
      first = false;
      return {
        late: [
          async () => {
            if (mine) await gate.promise;
            return { patch: { transcriptGist: mine ? "stale" : "fresh" } };
          },
        ],
      };
    });
    const { id } = seedMemo(store, "acted");
    await runner.drive(id);
    // A re-run of summarize (the first one's row is replaced, even at the same clock tick) wins over the stale late write.
    store.resetForRetry({ id, from: "summarize" });
    store.markStepStarted({ id, step: "summarize" });
    gate.resolve();
    await runner.idle();
    expect(store.getMemo(id)?.transcriptGist).toBeNull();
  });

  it("does not retry a non-transient error", async () => {
    const { state, handler } = failingTimes(99, new Error("400 bad request"));
    const { store, runner, delays } = setupRetry("transcribe", handler);
    const { id } = seedMemo(store, "received");
    await runner.drive(id);

    expect(state.calls).toBe(1);
    expect(delays).toEqual([]);
    expect(store.getMemo(id)?.state).toBe("failed");
    expect(stepRecord(store, id, "transcribe")).toMatchObject({ status: "failed", attempts: 1 });
  });

  it("fails a summarize that hangs past the guard on attempt 1", async () => {
    let aborted = false;
    const summarizer = createAgwSummarizer({
      client: createAgwClient({
        baseUrl: "http://agw.test",
        secret: "s",
        timeoutMs: 30,
        fetch: ((_input: string | URL | Request, init?: RequestInit) =>
          new Promise<Response>((_resolve, reject) => {
            init?.signal?.addEventListener("abort", () => {
              aborted = true;
              reject(init.signal?.reason);
            });
          })) as typeof fetch,
      }),
    });
    const handler: StepHandler = async () => {
      await summarizer.summarize({
        memoId: "m",
        route: "hermes",
        transcript: "t",
        replyText: null,
      });
      return {};
    };
    const { store, runner, delays } = setupRetry("summarize", handler);
    const { id } = seedMemo(store, "acted");
    await runner.drive(id);

    expect(aborted).toBe(true);
    expect(delays).toEqual([]);
    expect(store.getMemo(id)).toMatchObject({ state: "notified", failedStep: null });
    expect(stepRecord(store, id, "summarize")).toMatchObject({ status: "failed", attempts: 1 });
    expect(stepRecord(store, id, "summarize")?.error).toContain("timed out after 30 ms");
  });

  it("does not retry act after a request that may have been delivered", async () => {
    const { state, handler } = failingTimes(
      99,
      new TransientError("hermes timed out", "after_send"),
    );
    const { store, runner, delays } = setupRetry("act", handler);
    const { id } = seedMemo(store, "transcribed");
    await runner.drive(id);

    expect(state.calls).toBe(1);
    expect(delays).toEqual([]);
    expect(store.getMemo(id)).toMatchObject({ state: "failed", failedStep: "act" });
    expect(stepRecord(store, id, "act")).toMatchObject({ status: "failed", attempts: 1 });
  });

  it("retries act when the request provably never left", async () => {
    const { state, handler } = failingTimes(1, new TransientError("ECONNREFUSED", "before_send"));
    const { store, runner, delays } = setupRetry("act", handler);
    const { id } = seedMemo(store, "transcribed");
    await runner.drive(id);

    expect(state.calls).toBe(2);
    expect(delays).toEqual([2000]);
    expect(store.getMemo(id)?.state).toBe("notified");
    expect(stepRecord(store, id, "act")?.attempts).toBe(2);
  });

  it("retries notify on an after-send transient failure", async () => {
    const { state, handler } = failingTimes(1, new TransientError("apns 503", "after_send"));
    const { store, runner } = setupRetry("notify", handler);
    const { id } = seedMemo(store, "summarized");
    await runner.drive(id);

    expect(state.calls).toBe(2);
    expect(stepRecord(store, id, "notify")?.attempts).toBe(2);
  });

  it("stop() during a backoff re-runs nothing and leaves the step running, not failed", async () => {
    const { state, handler } = failingTimes(99, new TransientError("gateway 503", "after_send"));
    const { store, clock } = testStore();
    const events = createMemoEvents();
    const waiting = deferred();
    const handlers: Partial<Record<HandlerStep, StepHandler>> = { transcribe: handler };
    const runner = createRunner({
      store,
      handlers,
      events,
      clock,
      sleep: () => {
        waiting.resolve();
        return new Promise<void>(() => {});
      },
    });
    const { id } = seedMemo(store, "received");
    const driving = runner.drive(id);
    await waiting.promise;
    runner.stop();
    await driving;

    expect(state.calls).toBe(1);
    expect(store.getMemo(id)?.state).toBe("received");
    expect(stepRecord(store, id, "transcribe")).toMatchObject({
      status: "running",
      attempts: 2,
      error: "gateway 503",
    });
    expect(store.listNonTerminal().map((m) => m.id)).toEqual([id]);
  });

  it("does not retry when stop() was called before the failure", async () => {
    let stop: () => void = () => {};
    const state = { calls: 0 };
    const { store, clock } = testStore();
    const runner = createRunner({
      store,
      handlers: {
        transcribe: async () => {
          state.calls += 1;
          stop();
          throw new TransientError("gateway 503", "after_send");
        },
      },
      events: createMemoEvents(),
      clock,
      sleep: async () => {},
    });
    stop = () => runner.stop();
    const { id } = seedMemo(store, "received");
    await runner.drive(id);

    expect(state.calls).toBe(1);
    expect(store.getMemo(id)?.state).toBe("received");
    expect(stepRecord(store, id, "transcribe")?.status).toBe("running");
  });

  it("ends a wait behind another turn at stop(): the task never starts and the step stays running", async () => {
    const busy = deferred();
    let started = false;
    let parked = false;
    const { store, runner } = setup({
      transcribe: async ({ whileWaiting }) => {
        parked = true;
        await (whileWaiting ?? ((wait) => wait))(busy.promise);
        started = true;
        return {};
      },
    });
    const { id } = seedMemo(store, "received");
    const driving = runner.drive(id);
    await until(() => parked, "the drive parks behind the busy turn");
    runner.stop();
    busy.resolve();
    await driving;

    expect(started).toBe(false);
    expect(store.getMemo(id)?.state).toBe("received");
    expect(stepRecord(store, id, "transcribe")?.status).toBe("running");
  });

  it("starts a manual retry from attempts 1", async () => {
    const { state, handler } = failingTimes(3, new TransientError("gateway 503", "after_send"));
    const { store, runner } = setupRetry("transcribe", handler);
    const { id } = seedMemo(store, "received");
    await runner.drive(id);
    expect(stepRecord(store, id, "transcribe")?.attempts).toBe(3);

    runner.retry({ id, from: "transcribe" });
    await runner.idle();

    expect(state.calls).toBe(4);
    expect(store.getMemo(id)?.state).toBe("notified");
    expect(stepRecord(store, id, "transcribe")).toMatchObject({ status: "done", attempts: 1 });
  });
});
