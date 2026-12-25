import type { AskPushes } from "./asks.js";
import type { bindPhaseUpdates } from "./phases.js";

/**
 * What `index.ts` has to run for notifications, behind one handle: start and stop the ask reminders, stop reacting to memo and
 * ask events (only once the listener is closed, so what a last request creates or closes is still pushed), wait for the pushes still in flight, then close the APNs transport (when there is one). Close only after `idle`, so a push in
 * flight is never cut off.
 */
export interface NotifyLifecycle {
  start(): void;
  /** Ends the reminder timer only: ask and phase events still push. */
  stopReminders(): void;
  /** Stops reacting to memo and ask events. */
  stop(): void;
  idle(): Promise<void>;
  close(): Promise<void>;
}

export function createNotifyLifecycle(deps: {
  phases: ReturnType<typeof bindPhaseUpdates>;
  asks: AskPushes;
  /** The APNs transport's `close`; absent for the log notifier and the fakes. */
  closeTransport?: (() => Promise<void>) | undefined;
}): NotifyLifecycle {
  const { phases, asks, closeTransport } = deps;
  let closing: Promise<void> | undefined;
  return {
    start() {
      asks.start();
    },
    stopReminders() {
      asks.stopReminders();
    },
    stop() {
      phases.stop();
      asks.stop();
    },
    async idle() {
      await Promise.all([phases.idle(), asks.idle()]);
    },
    close() {
      closing ??= closeTransport?.() ?? Promise.resolve();
      return closing;
    },
  };
}
