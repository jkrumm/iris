import { systemSleep, type Clock, type Sleep } from "../ports/clock.js";
import { transientKind, type TransientKind } from "../ports/transient.js";
import { log } from "../telemetry/log.js";
import { traceIdFromMemoId, withRootSpan, withSpan } from "../telemetry/trace.js";
import { MemoError } from "./errors.js";
import { memoEvent, type MemoEvents } from "./events.js";
import {
  advance,
  canRetryFrom,
  isOptionalStep,
  nextStep,
  stepsOf,
  STEPS,
  type HandlerStep,
  type Memo,
  type MemoColumnPatch,
  type MemoPatch,
  type MemoState,
  type Step,
} from "./memo.js";
import type { MemoStore } from "./store.js";

/** Thrown out of `whileWaiting` once `stop()` ran: the step is left running for the next boot, like an interrupted backoff. */
class Stopped extends Error {
  constructor() {
    super("runner stopped");
    this.name = "Stopped";
  }
}

export interface StepResult {
  usage?: unknown;
  costUsd?: number;
  /** Memo data columns to write atomically with the step completion. */
  patch?: MemoPatch;
  /**
   * Work that outlives the step: it starts once the step is complete, so the next step never waits for it. Each piece runs
   * alone (with the step's transient retries) and lands as its own late patch; a piece that fails for good marks the
   * step's row failed (the memo stays as it is, `POST /retry` from the step re-runs it), and one that has nothing to
   * write returns null.
   */
  late?: readonly LateWork[];
}

/** What a late piece writes: memo columns and, when it has them, the step's usage and cost. */
export interface LateResult {
  patch: MemoColumnPatch;
  usage?: unknown;
  costUsd?: number;
}

export type LateWork = () => Promise<LateResult | null>;

export interface StepContext {
  memo: Memo;
  /**
   * Wraps a wait that depends on another memo (a thread's turn ahead). While it is pending the memo gives up its
   * `driveAll` slot, so a parked waiter never keeps an unrelated memo from starting; the slot is taken back (queueing
   * behind whoever has it) before the wrapped promise settles. Outside `driveAll` it just awaits.
   */
  whileWaiting?: <T>(wait: Promise<T>) => Promise<T>;
  /** The handler wrote something clients should see before the step ends: publishes a flag-change `memo.updated`. */
  changed?: () => void;
}

export type StepHandler = (ctx: StepContext) => Promise<StepResult>;

/** A handler per step; `actChat` is `act` of a memo with a receiver, which goes to the factory instead of Hermes. */
export type StepHandlers = Partial<Record<HandlerStep, StepHandler>> & { actChat?: StepHandler };

export interface Runner {
  /**
   * Runs the memo forward from its current state until it parks, finishes or fails. Single-flight
   * per memo: a call while one is running joins it, and the loop re-checks state before settling.
   */
  drive(id: string): Promise<void>;
  /** Startup recovery: resumes every memo that was mid-pipeline, at most `MAX_CONCURRENT_DRIVES` at a time. */
  driveAll(): Promise<void>;
  /**
   * Graceful shutdown, step one: no new memo starts and no running loop starts another step. The
   * step currently executing finishes and completes normally. Not reversible.
   */
  stop(): void;
  /** Ids of the memos currently being driven. */
  inflightIds(): string[];
  /** Resolves once no memo is in flight, no `driveAll` is running and no late work is pending. Never throws. */
  idle(): Promise<void>;
  /**
   * Resets a failed memo to before `from` and drives it in the background. Returns the reset memo. `from` is a step of the
   * memo's pipeline (`stepsOf`), at or before the one that failed; an old memo that failed at `route` retries from `act`. A
   * `notified` memo whose optional `from` step failed retries too (its result is filled in later).
   */
  retry(params: { id: string; from: Step }): Memo;
}

const MAX_CONCURRENT_DRIVES = 3;

/** Backoff before each automatic retry of a transient failure: two retries, so three tries in all. */
export const RETRY_DELAYS_MS = [2_000, 8_000] as const;

/** A delivery to a factory chat is one message however often it is sent: again every 30 s for 15 min. */
export const CHAT_RETRY_DELAY_MS = 30_000;
export const CHAT_RETRIES = 30;

/**
 * Whether a transient failure is worth another try. `act` delivers a side effect (a Hermes turn), so it only retries
 * when the request provably never reached the destination; every other step is safe to repeat.
 */
const retryable = (step: HandlerStep, kind: TransientKind | null) =>
  kind !== null && (step !== "act" || kind === "before_send");

/** The backoff before the next try of a step that failed on try `tries`, undefined when it is not worth another. */
const retryDelay = (step: HandlerStep, tries: number, err: unknown, chat = false) => {
  if (chat && step === "act") {
    return tries <= CHAT_RETRIES && transientKind(err) !== null ? CHAT_RETRY_DELAY_MS : undefined;
  }
  const delayMs = RETRY_DELAYS_MS[tries - 1];
  return delayMs !== undefined && retryable(step, transientKind(err)) ? delayMs : undefined;
};

const errorMessage = (err: unknown) => (err instanceof Error ? err.message : String(err));

const logDriveFailure = (id: string) => (err: unknown) =>
  log("runner.drive_failed", { memo_id: id, error: errorMessage(err) });

export function createRunner(deps: {
  store: MemoStore;
  handlers: StepHandlers;
  events: MemoEvents;
  clock: Clock;
  /** Waits out a retry's backoff; tests inject an instant one. */
  sleep?: Sleep;
  /** Called once a memo is committed as `notified`; it holds `idle()` and must not throw. */
  onNotified?: (id: string) => Promise<void>;
}): Runner {
  const { store, handlers, events, clock, sleep = systemSleep, onNotified } = deps;
  const inflight = new Map<string, Promise<void>>();
  const driveAlls = new Set<Promise<void>>();
  /** Late work of completed steps; it holds `idle()`, so a shutdown lets it land before the database closes. */
  const background = new Set<Promise<void>>();
  const rerun = new Set<string>();
  let stopping = false;
  // Cuts a retry's backoff short when `stop()` is called.
  const stopped = Promise.withResolvers<void>();
  // `stopping` flips from `stop()` while a loop awaits; reading it through a call keeps that visible to the linter.
  const isStopping = () => stopping;
  const warnedNoHandler = new Set<HandlerStep>();

  // `driveAll` slots: at most `MAX_CONCURRENT_DRIVES` held at once. A memo parked on a thread queue lets its slot go.
  let freeSlots = MAX_CONCURRENT_DRIVES;
  const slotWaiters: (() => void)[] = [];
  const takeSlot = () =>
    freeSlots > 0
      ? (freeSlots--, Promise.resolve())
      : new Promise<void>((resolve) => slotWaiters.push(resolve));
  const giveSlot = () => {
    const next = slotWaiters.shift();
    if (next) next();
    else freeSlots++;
  };
  /** One per `driveAll` call waiting on or holding a slot; several can name the same memo, each is released and returned on its own. */
  interface Slot {
    held: boolean;
  }
  const slotsOf = new Map<string, Set<Slot>>();

  const publish = (id: string, step: Step | null, flagChange?: true) => {
    const memo = store.getMemo(id);
    if (memo) events.publish(memoEvent({ memo, step, clock, ...(flagChange && { flagChange }) }));
  };

  /** The memo plus the step and handler to run next, or null when the loop should stop. */
  function nextRunnable(id: string) {
    if (stopping) return null;
    const memo = store.getMemo(id);
    if (!memo) return null;
    const step = nextStep({ state: memo.state, mode: memo.mode, to: memo.to });
    if (!step) return null;
    const handler = step === "act" && memo.to ? handlers.actChat : handlers[step];
    if (!handler) {
      if (!warnedNoHandler.has(step)) {
        warnedNoHandler.add(step);
        log("runner.no_handler", { memo_id: id, step });
      }
      return null;
    }
    return { memo, step, handler };
  }

  /**
   * Runs the handler, repeating it after a backoff while it keeps failing transiently; the last error propagates. Null
   * when `stop()` interrupted a retry: the step is neither done nor failed, and the next boot's `driveAll` re-runs it.
   */
  async function attempt(params: { memo: Memo; step: HandlerStep; handler: StepHandler }) {
    const { memo, step, handler } = params;
    // A wait behind another turn ends at `stop()` and never lets the task start afterwards: the handler throws `Stopped`.
    const untilStop = async <T>(wait: Promise<T>): Promise<T> => {
      const cut = stopped.promise.then(() => {
        throw new Stopped();
      });
      const result = await Promise.race([wait, cut]);
      if (isStopping()) throw new Stopped();
      return result;
    };
    const whileWaiting = async <T>(wait: Promise<T>): Promise<T> => {
      const held = [...(slotsOf.get(memo.id) ?? [])].filter((slot) => slot.held);
      if (held.length === 0) return untilStop(wait);
      for (const slot of held) {
        slot.held = false;
        giveSlot();
      }
      try {
        return await untilStop(wait);
      } finally {
        for (const slot of held) {
          await takeSlot();
          slot.held = true;
        }
      }
    };
    for (let tries = 1; ; tries++) {
      try {
        return await withSpan(`memo.${step}`, { memo_id: memo.id, step, attempt: tries }, () =>
          handler({ memo, whileWaiting, changed: () => publish(memo.id, step, true) }),
        );
      } catch (err) {
        if (err instanceof Stopped) return null;
        const delayMs = retryDelay(step, tries, err, memo.to !== null);
        if (delayMs === undefined) throw err;
        if (stopping) return null;
        const error = errorMessage(err);
        if (store.markStepRetrying({ id: memo.id, step, error }) === null) throw err;
        log("step.retry", { memo_id: memo.id, step, attempt: tries + 1, delay_ms: delayMs, error });
        const wait = () => Promise.race([sleep(delayMs), stopped.promise]);
        await withSpan(
          "memo.retry_wait",
          { memo_id: memo.id, step, attempt: tries + 1, delay_ms: delayMs, error },
          // A chat's quarter hour of waits must not hold a `driveAll` slot.
          () =>
            memo.to === null
              ? wait()
              : whileWaiting(wait()).catch((cut: unknown) => {
                  if (!(cut instanceof Stopped)) throw cut;
                }),
        );
        if (isStopping()) return null;
      }
    }
  }

  /**
   * One piece of a step's late work: retried like the step on a transient failure, then written to the memo under the
   * step's row (compare-and-set on its start, so a re-run of the step is never overwritten by the run before it) and
   * published as a flag-change `memo.updated` (clients refetch; no alert, no `memo.done`).
   */
  async function runLate(params: {
    memo: Memo;
    step: HandlerStep;
    startedAt: string;
    work: LateWork;
  }) {
    const { memo, step, startedAt, work } = params;
    for (let tries = 1; ; tries++) {
      try {
        const result = await withSpan(
          `memo.${step}_late`,
          { memo_id: memo.id, step, attempt: tries },
          work,
        );
        if (!result) return;
        if (store.completeLate({ id: memo.id, step, startedAt, ...result })) {
          publish(memo.id, step, true);
        } else {
          log("step.late_dropped", { memo_id: memo.id, step });
        }
        return;
      } catch (err) {
        const error = errorMessage(err);
        const delayMs = retryDelay(step, tries, err);
        if (delayMs === undefined) {
          log("step.late_failed", { memo_id: memo.id, step, error });
          if (store.failLate({ id: memo.id, step, startedAt, error })) publish(memo.id, step, true);
          return;
        }
        if (stopping) return;
        log("step.retry", { memo_id: memo.id, step, attempt: tries + 1, delay_ms: delayMs, error });
        await withSpan(
          "memo.retry_wait",
          { memo_id: memo.id, step, attempt: tries + 1, delay_ms: delayMs, error },
          () => Promise.race([sleep(delayMs), stopped.promise]),
        );
        if (isStopping()) return;
      }
    }
  }

  function startLate(memo: Memo, step: HandlerStep, late: readonly LateWork[]) {
    const startedAt = store.listStepRecords(memo.id).find((r) => r.step === step)?.startedAt;
    if (startedAt === undefined) return;
    for (const work of late) {
      const task: Promise<void> = runLate({ memo, step, startedAt, work })
        .catch((err: unknown) =>
          log("runner.late_failed", { memo_id: memo.id, step, error: errorMessage(err) }),
        )
        .finally(() => background.delete(task));
      background.add(task);
    }
  }

  function failStep(memo: Memo, step: HandlerStep, error: string) {
    if (!store.markStepFailed({ id: memo.id, step, from: memo.state, error })) {
      log("runner.lost_fail", { memo_id: memo.id, step, from: memo.state, error });
      return;
    }
    log("step.failed", { memo_id: memo.id, step, error });
    publish(memo.id, step);
  }

  /**
   * Returns false when the memo failed, or lost its state to a concurrent writer. Only the handler
   * (and the outcome check) can fail the step; a store error is bookkeeping and propagates.
   */
  async function runStep(params: { memo: Memo; step: HandlerStep; handler: StepHandler }) {
    const { memo, step, handler } = params;
    store.markStepStarted({ id: memo.id, step });
    let result: StepResult | null;
    try {
      result = await attempt({ memo, step, handler });
    } catch (err) {
      const error = errorMessage(err);
      if (isOptionalStep(step)) {
        // The step stays failed on the timeline; the memo carries on without its result.
        if (!store.skipStep({ id: memo.id, step, from: memo.state, error })) {
          log("runner.lost_skip", { memo_id: memo.id, step, from: memo.state, error });
          return false;
        }
        log("step.skipped", { memo_id: memo.id, step, error });
        publish(memo.id, step);
        return true;
      }
      failStep(memo, step, error);
      return false;
    }
    if (result === null) return false;
    let to: MemoState;
    try {
      to = advance({ state: memo.state, step, mode: memo.mode, to: memo.to });
    } catch (err) {
      // A handler that asks for something its step cannot do is a real failure, optional step or not.
      failStep(memo, step, errorMessage(err));
      return false;
    }
    let completed: boolean;
    try {
      completed = store.completeStep({
        id: memo.id,
        step,
        from: memo.state,
        to,
        usage: result.usage,
        costUsd: result.costUsd,
        patch: result.patch,
      });
    } catch (err) {
      // Not a step failure: the handler ran, the store did not. Propagate; the step row stays running.
      log("runner.bookkeeping_failed", { memo_id: memo.id, step, error: errorMessage(err) });
      throw err;
    }
    if (!completed) {
      log("runner.lost_transition", { memo_id: memo.id, step, from: memo.state, to });
      return false;
    }
    publish(memo.id, step);
    if (to === "notified" && onNotified) {
      const task: Promise<void> = onNotified(memo.id)
        .catch((err: unknown) =>
          log("runner.on_notified_failed", { memo_id: memo.id, error: errorMessage(err) }),
        )
        .finally(() => background.delete(task));
      background.add(task);
    }
    if (result.late?.length) startLate(memo, step, result.late);
    return true;
  }

  async function pass(id: string) {
    const first = nextRunnable(id);
    if (!first) return;
    await withRootSpan(
      {
        traceId: traceIdFromMemoId(id),
        name: "memo",
        kind: "internal",
        attrs: { memo_id: id, mode: first.memo.mode, device: first.memo.device },
      },
      async (root) => {
        for (let next = nextRunnable(id); next; next = nextRunnable(id)) {
          if (await runStep(next)) continue;
          if (store.getMemo(id)?.state === "failed") root.fail();
          return;
        }
      },
    );
  }

  async function loop(id: string) {
    try {
      do {
        rerun.delete(id);
        await pass(id);
      } while (rerun.has(id) && !isStopping());
    } finally {
      // Same tick as the rerun check: no drive() can slip in between and be dropped.
      inflight.delete(id);
    }
  }

  function drive(id: string) {
    const running = inflight.get(id);
    if (stopping) return running ?? Promise.resolve();
    if (running) {
      rerun.add(id);
      return running;
    }
    const started = Promise.resolve().then(() => loop(id));
    inflight.set(id, started);
    return started;
  }

  /** Drives one memo from a `driveAll` slot, waiting its turn for one. */
  async function driveInSlot(id: string) {
    const slot: Slot = { held: false };
    const slots = slotsOf.get(id) ?? new Set<Slot>();
    slots.add(slot);
    slotsOf.set(id, slots);
    try {
      await takeSlot();
      slot.held = true;
      if (!isStopping()) await drive(id).catch(logDriveFailure(id));
    } finally {
      if (slot.held) giveSlot();
      slots.delete(slot);
      if (slots.size === 0) slotsOf.delete(id);
    }
  }

  return {
    drive,

    async driveAll() {
      // One task per memo, started in order as slots free up.
      const ids = store.listNonTerminal().map((memo) => memo.id);
      const run = Promise.all(ids.map(driveInSlot)).then(() => undefined);
      driveAlls.add(run);
      try {
        await run;
      } finally {
        driveAlls.delete(run);
      }
    },

    stop() {
      stopping = true;
      stopped.resolve();
    },

    inflightIds: () => Array.from(inflight.keys()),

    async idle() {
      while (inflight.size > 0 || driveAlls.size > 0 || background.size > 0) {
        await Promise.allSettled([...inflight.values(), ...driveAlls, ...background]);
      }
    },

    retry({ id, from }) {
      const memo = store.getMemo(id);
      if (!memo) throw new MemoError("not_found", `memo ${id} not found`);
      if (from === "ingest" || !STEPS.includes(from)) {
        throw new MemoError("bad_request", `cannot retry from ${from}`);
      }
      if (!stepsOf(memo.mode, memo.to).includes(from)) {
        throw new MemoError(
          "bad_request",
          `cannot retry from ${from}: mode ${memo.mode} has no such step`,
        );
      }
      // A finished memo retries only an optional step that failed on the way, or whose late summary never landed (a restart cut it).
      const skippedOptional =
        memo.state === "notified" &&
        isOptionalStep(from) &&
        store
          .listStepRecords(id)
          .some(
            (r) =>
              r.step === from &&
              (r.status === "failed" || (r.status === "done" && memo.summary === null)),
          );
      if (!skippedOptional) {
        if (memo.state !== "failed" || !memo.failedStep) {
          throw new MemoError("bad_state", `memo ${id} is ${memo.state}, only failed memos retry`);
        }
        const { failedStep, mode, to } = memo;
        if (!canRetryFrom({ from, failedStep, mode, to })) {
          throw new MemoError(
            "bad_request",
            `cannot retry from ${from}: failed at ${memo.failedStep}`,
          );
        }
      }
      if (!store.resetForRetry({ id, from })) {
        throw new MemoError("bad_state", `memo ${id} is no longer failed`);
      }
      publish(id, null);
      drive(id).catch(logDriveFailure(id));
      const reset = store.getMemo(id);
      if (!reset) throw new MemoError("not_found", `memo ${id} not found`);
      return reset;
    },
  };
}
