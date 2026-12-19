import type { Ask } from "../ask/ask.js";
import type { Memo, Summary } from "../memo/memo.js";

export interface Notifier {
  /**
   * Tells the user the memo is done. A throw fails the notify step, which is retryable. `ask` is the open ask of the memo's reply: the
   * announcement is then that ask's alert (its category and options) in place of the memo's own, so the user hears of it once.
   */
  notify(params: {
    memo: Memo;
    summary: Summary;
    ask?: { ask: Ask; badge: number };
  }): Promise<void>;
  /**
   * Best-effort Live Activity update for a state change. `stepTitle` is the title (never the detail) of the tool step `act` is running; it
   * rides a `processing` update as the headline. Never throws into the pipeline.
   */
  phase(params: { memo: Memo; stepTitle?: string }): Promise<void>;
  /**
   * Pushes a banner that belongs to no memo (a session ended, a job result) to every device with an APNs token. A tap only opens the
   * app. Never throws: `delivered` counts the accepted sends, a refused or transient one is logged. `key` replaces an earlier banner.
   */
  announce(params: { title: string; body: string; key?: string }): Promise<{ delivered: number }>;
  /**
   * One alert for a post to every device with an APNs token, collapsed per conversation; a tap opens the conversation. While a
   * Mac is in use it is held from the phone: the Mac banners the post itself. Never throws; `delivered` counts the accepted sends.
   */
  post(params: {
    postId: string;
    threadId: string;
    title: string;
    body: string;
  }): Promise<{ delivered: number }>;
  /**
   * A new open ask, or its one reminder: an alert to every device with an APNs token. The reminder shares the ask's collapse id, so it
   * replaces the banner. Never throws; `delivered` counts the accepted sends.
   */
  askAlert(params: { ask: Ask; badge: number; reminder: boolean }): Promise<{ delivered: number }>;
  /**
   * An ask that is no longer open: a silent push to every device, so its banner goes and the badge reads `badge`. Never throws.
   */
  askClosed(params: { id: string; badge: number }): Promise<{ delivered: number }>;
}
