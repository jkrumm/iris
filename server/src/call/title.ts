import type { Summarizer } from "../ports/summarizer.js";
import { transientKind } from "../ports/transient.js";
import { log } from "../telemetry/log.js";
import { clipTitle, titleSource } from "./call.js";
import type { CallStore } from "./store.js";

export interface CallTitles {
  /** Names an ended call once; resolves when it has, or when it is left as it is. Never rejects. */
  make(callId: string): Promise<void>;
}

/**
 * The headline of an ended call, from what was said in it. A call stays pending until its attempt is settled: without a summarizer,
 * and after a failure that another try may pass, the next boot asks again; any other failure leaves the length as its headline.
 */
export function createCallTitles(deps: {
  store: Pick<CallStore, "get" | "messages" | "setTitle" | "titleDone">;
  summarizer: Pick<Summarizer, "title"> | undefined;
  /** The memos whose wire form changed, so clients fetch them again. */
  changed: (memoIds: readonly string[]) => void;
  now: () => string;
}): CallTitles {
  const { store, summarizer } = deps;
  const running = new Map<string, Promise<void>>();

  const attempt = async (id: string) => {
    const record = store.get(id);
    if (!record || !summarizer) return;
    const text = titleSource(store.messages(id), record.language);
    if (text === null) return store.titleDone(id);
    try {
      const headline = clipTitle(await summarizer.title({ memoId: id, text }));
      deps.changed(store.setTitle({ id, headline, at: deps.now() }));
    } catch (err) {
      log("call.title_failed", { call_id: id, error: String(err) });
      if (transientKind(err) === null) store.titleDone(id);
    }
  };

  return {
    make(id) {
      let work = running.get(id);
      if (!work) {
        work = attempt(id)
          // The store may be closed under a call that a drain left behind.
          .catch((err: unknown) => log("call.title_failed", { call_id: id, error: String(err) }))
          .finally(() => running.delete(id));
        running.set(id, work);
      }
      return work;
    },
  };
}
