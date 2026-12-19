import type { Notifier } from "../ports/notifier.js";
import { log } from "../telemetry/log.js";

/** The stand-in notifier while APNs is not configured: one log line, no transcript, spoken text or ask question. */
export function createLogNotifier(opts: { logger?: typeof log } = {}): Notifier {
  const logger = opts.logger ?? log;
  return {
    async notify({ memo, summary, ask }) {
      logger("notify.log", {
        memo_id: memo.id,
        device: memo.device,
        headline: summary.headline,
        detail: summary.detail,
        ...(ask && { ask_id: ask.ask.id }),
      });
    },
    async phase() {},
    async announce() {
      logger("notify.notice", {});
      return { delivered: 0 };
    },
    async post({ postId, threadId }) {
      logger("notify.post", { memo_id: postId, thread_id: threadId });
      return { delivered: 0 };
    },
    async askAlert({ ask, badge, reminder }) {
      logger("notify.ask", { ask_id: ask.id, badge, reminder });
      return { delivered: 0 };
    },
    async askClosed({ id, badge }) {
      logger("notify.ask_closed", { ask_id: id, badge });
      return { delivered: 0 };
    },
  };
}
