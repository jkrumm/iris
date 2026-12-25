import type { Ask } from "../ask/ask.js";
import { ASK_SWEEP_MS, type AskEvent, type AskService } from "../ask/service.js";
import type { Clock } from "../ports/clock.js";
import type { Notifier } from "../ports/notifier.js";
import { log } from "../telemetry/log.js";

/** The one reminder goes out this long before an ask's fallback or expiry. */
const ASK_REMINDER_LEAD_MS = 30 * 60 * 1000;
/** An ask gets its reminder only when it has been open longer than this at that time: a quick one is answered unbothered. */
const ASK_REMINDER_MIN_OPEN_MS = 2 * 60 * 60 * 1000;

/**
 * Turns ask events into pushes. A new open ask alerts every device; an ask that closes (answered, lapsed or withdrawn) clears its
 * banner everywhere. Each open ask also gets its one reminder. Sends are best effort: a failure is a log line, never a thrown error.
 */
export interface AskPushes {
  /** Starts the reminder timer. */
  start(): void;
  /** One reminder pass: what the timer runs, exposed so a test does not wait for it. */
  remind(): void;
  /** Stops the reminder timer; ask events still push. */
  stopReminders(): void;
  /** Stops the reminder timer and stops reacting to ask events. */
  stop(): void;
  /** Resolves once the pushes in flight have settled. */
  idle(): Promise<void>;
}

/** Due for its reminder: inside the window before its time, and open longer than the minimum by then. */
function isReminderDue(ask: Ask, nowMs: number): boolean {
  if (ask.dueAt === null) return false;
  const dueMs = Date.parse(ask.dueAt);
  const reminderMs = dueMs - ASK_REMINDER_LEAD_MS;
  if (nowMs < reminderMs || nowMs >= dueMs) return false;
  return reminderMs - Date.parse(ask.createdAt) > ASK_REMINDER_MIN_OPEN_MS;
}

export function createAskPushes(deps: {
  asks: AskService;
  notifier: Notifier;
  clock: Clock;
  reminderEveryMs?: number;
}): AskPushes {
  const { asks, notifier, clock, reminderEveryMs = ASK_SWEEP_MS } = deps;
  const sending = new Set<Promise<void>>();
  // Asks already reminded, kept to the open ones: a reminder is sent once per ask in this process.
  const reminded = new Set<string>();
  const unsubscribe = asks.subscribe((event) => onEvent(event));
  let timer: ReturnType<typeof setInterval> | undefined;

  const track = (sent: Promise<{ delivered: number }>) => {
    const done: Promise<void> = sent
      .then(
        () => undefined,
        (err: unknown) => {
          log("ask.push_failed", { error: String(err) });
        },
      )
      .finally(() => {
        sending.delete(done);
      });
    sending.add(done);
  };

  function onEvent(event: AskEvent) {
    const ask = asks.get(event.id);
    if (event.state === "open") {
      // An ask of a reply is announced by its memo's own alert (notify step), which carries the ask: a second push would be two banners.
      if (ask.origin === "reply") return;
      track(
        notifier.askAlert({ ask, badge: asks.list({ state: "open" }).length, reminder: false }),
      );
      return;
    }
    // An outcome is reported on an ask that closed earlier, whose banner already went: nothing to send again.
    if (ask.outcome !== null) return;
    track(notifier.askClosed({ id: ask.id, badge: asks.list({ state: "open" }).length }));
  }

  function remind() {
    try {
      const open = asks.list({ state: "open" });
      const openIds = new Set(open.map((ask) => ask.id));
      for (const id of reminded) if (!openIds.has(id)) reminded.delete(id);
      const nowMs = clock.now().getTime();
      for (const ask of open) {
        if (reminded.has(ask.id) || !isReminderDue(ask, nowMs)) continue;
        reminded.add(ask.id);
        track(notifier.askAlert({ ask, badge: open.length, reminder: true }));
      }
    } catch (err) {
      log("ask.reminder_failed", { error: String(err) });
    }
  }

  function stopReminders() {
    if (timer) clearInterval(timer);
    timer = undefined;
  }

  return {
    start() {
      if (timer) return;
      timer = setInterval(remind, reminderEveryMs);
    },
    remind,
    stopReminders,
    stop() {
      unsubscribe();
      stopReminders();
    },
    async idle() {
      while (sending.size > 0) await Promise.all(sending);
    },
  };
}
