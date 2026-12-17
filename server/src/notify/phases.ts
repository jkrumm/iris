import type { MemoEvent, MemoEvents } from "../memo/events.js";
import type { ReplyProgress } from "../memo/progress.js";
import type { MemoStore } from "../memo/store.js";
import type { DeviceStore } from "../ports/devices.js";
import type { Notifier } from "../ports/notifier.js";
import { log } from "../telemetry/log.js";

/** The least time between two step-title pushes of one memo; the latest title waits for the window and wins. */
export const STEP_PUSH_INTERVAL_MS = 4000;

interface Slot {
  dirty: boolean;
  running: boolean;
  done: Promise<void>;
  /** The title of the tool step running now; null outside `act`. */
  title: string | null;
  /** The title the last push carried; null when it carried none. */
  sentTitle: string | null;
  /** When the last push started (epoch ms). */
  sentAt: number;
  timer: ReturnType<typeof setTimeout> | undefined;
  /** The memo ended (failed or notified): the slot goes once its last send is out. */
  final: boolean;
}

/**
 * Forwards memo state changes to `notifier.phase` as Live Activity updates. `receiving` has no
 * activity yet and `notified` is the `end` push's job, so neither sends. Per memo the sends are
 * serialised and coalesced: while one is in flight, further events only mark the memo dirty and
 * the next send reads the memo fresh (latest state wins). Errors are logged, never thrown.
 *
 * While `act` runs, a tool step that starts sets the memo's step title (its `title`, never its `detail`): it goes out with the next
 * push, or alone when it differs from the title last sent, at most once per `stepIntervalMs`, the latest title winning. Any memo
 * event clears the title, so a step title never outlives `act`.
 */
export function bindPhaseUpdates(deps: {
  events: MemoEvents;
  store: MemoStore;
  devices: DeviceStore;
  notifier: Notifier;
  progress?: ReplyProgress | undefined;
  stepIntervalMs?: number;
}): { stop(): void; idle(): Promise<void> } {
  const { events, store, devices, notifier, progress } = deps;
  const stepIntervalMs = deps.stepIntervalMs ?? STEP_PUSH_INTERVAL_MS;
  const slots = new Map<string, Slot>();
  let stopped = false;

  async function drain(id: string, slot: Slot) {
    while (slot.dirty) {
      slot.dirty = false;
      try {
        const memo = store.getMemo(id);
        if (!memo || memo.state === "receiving" || memo.state === "notified") continue;
        slot.sentAt = Date.now();
        slot.sentTitle = slot.title;
        await notifier.phase({ memo, ...(slot.title !== null && { stepTitle: slot.title }) });
      } catch (err) {
        log("notify.phase_failed", { memo_id: id, error: String(err) });
      }
    }
    slot.running = false;
    if (slot.final) slots.delete(id);
  }

  function send(id: string, slot: Slot) {
    slot.dirty = true;
    if (slot.running) return;
    slot.running = true;
    slot.done = drain(id, slot);
  }

  function slotOf(id: string): Slot {
    const found = slots.get(id);
    if (found) return found;
    const slot: Slot = {
      dirty: false,
      running: false,
      done: Promise.resolve(),
      title: null,
      sentTitle: null,
      sentAt: Number.NEGATIVE_INFINITY,
      timer: undefined,
      final: false,
    };
    slots.set(id, slot);
    return slot;
  }

  const unsubscribe = events.subscribe((event: MemoEvent) => {
    if (event.flagChange) return;
    const slot = slots.get(event.id);
    if (slot) {
      clearTimeout(slot.timer);
      slot.timer = undefined;
      slot.title = null;
    }
    const ended = event.state === "notified" || event.state === "failed";
    if (event.state === "receiving" || event.state === "notified") {
      if (slot && !slot.running) slots.delete(event.id);
      else if (slot) slot.final = true;
      return;
    }
    if (slot?.running) {
      slot.dirty = true;
      if (ended) slot.final = true;
      return;
    }
    if (!devices.getActivityToken(event.id)) {
      if (slot) slots.delete(event.id);
      return;
    }
    const next = slotOf(event.id);
    if (ended) next.final = true;
    send(event.id, next);
  });

  const unsubscribeProgress = progress?.subscribe((event) => {
    if (stopped || event.type !== "activity" || event.state !== "started") return;
    if (event.tool === "commentary" || event.title === "") return;
    if (!devices.getActivityToken(event.id)) return;
    const slot = slotOf(event.id);
    slot.title = event.title;
    if (slot.title === slot.sentTitle || slot.timer !== undefined) return;
    const wait = slot.sentAt + stepIntervalMs - Date.now();
    if (wait <= 0) return send(event.id, slot);
    slot.timer = setTimeout(() => {
      slot.timer = undefined;
      if (stopped || slot.title === null || slot.title === slot.sentTitle) return;
      send(event.id, slot);
    }, wait);
  });

  return {
    stop() {
      stopped = true;
      unsubscribe();
      unsubscribeProgress?.();
      for (const slot of slots.values()) clearTimeout(slot.timer);
    },
    async idle() {
      while (Array.from(slots.values()).some((s) => s.running)) {
        await Promise.all(Array.from(slots.values(), (s) => s.done));
      }
    },
  };
}
