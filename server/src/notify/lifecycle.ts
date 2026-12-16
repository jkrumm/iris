import type { AskPushes } from "./asks.js";
import type { bindPhaseUpdates } from "./phases.js";

/**
 * What `index.ts` has to run for notifications, behind one handle: start the ask reminders, stop reacting to memo and ask events,
 * wait for the pushes still in flight, then close the APNs transport (when there is one). Close only after `idle`, so a push in
 * flight is never cut off.
 */
export interface NotifyLifecycle {
  start(): void;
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
