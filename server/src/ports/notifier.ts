import type { Memo, Summary } from "../memo/memo.js";

export interface Notifier {
  /** Tells the user the memo is done. A throw fails the notify step, which is retryable. */
  notify(params: { memo: Memo; summary: Summary }): Promise<void>;
  /** Best-effort Live Activity update for a state change. Never throws into the pipeline. */
  phase(params: { memo: Memo }): Promise<void>;
  /**
   * Pushes a banner that belongs to no memo (a session ended, a job result) to every device with an APNs token. A tap only opens the
   * app. Never throws: `delivered` counts the accepted sends, a refused or transient one is logged. `key` replaces an earlier banner.
   */
  announce(params: { title: string; body: string; key?: string }): Promise<{ delivered: number }>;
}
