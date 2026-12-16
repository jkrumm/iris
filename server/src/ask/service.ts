import { MemoError } from "../memo/errors.js";
import type { Clock } from "../ports/clock.js";
import type { DeviceStore } from "../ports/devices.js";
import { log } from "../telemetry/log.js";
import {
  ASK_RETENTION_MS,
  assertFuture,
  canonicalJson,
  dueAtOf,
  normalizeAnswer,
  normalizeAsk,
  type Ask,
  type AskInput,
  type AskLink,
  type AskState,
  type OutcomeTone,
} from "./ask.js";
import type { AskStore } from "./store.js";

/** `ask.updated` on the event stream: an ask was created, closed, or got an outcome. */
export interface AskEvent {
  id: string;
  state: AskState;
}
export type AskListener = (event: AskEvent) => void;

/**
 * What an answer or a withdraw came to. `done`: this call changed the ask. `same`: a repeat of what stands. `conflict`: another
 * answer stands. `closed`: the ask lapsed or was withdrawn (an answer), or was answered or lapsed (a withdraw).
 */
export type CloseResult = { result: "done" | "same" | "conflict" | "closed"; ask: Ask };

/**
 * What answering an ask of origin `reply` does first: it makes the answer the next turn of the ask's conversation. A throw refuses the
 * answer and the ask stays open.
 */
export type ReplyAnswerHook = (params: {
  ask: Ask;
  option: { id: string; label: string } | null;
  text: string | null;
  device: string;
}) => void;

export interface AskService {
  /**
   * 201 when `created`, 200 for a replay of the same body; another body under the same key is a 409 `conflict`. `link` makes it an ask
   * of origin `reply`, which belongs to that memo and conversation.
   */
  create(params: { caller: string; key: string; input: AskInput; link?: AskLink }): {
    ask: Ask;
    created: boolean;
  };
  /** The ask of origin `reply` of the memo, whatever its state; null when it has none. */
  forMemo(memoId: string): Ask | null;
  /** The open asks of origin `reply` in the conversation. */
  openInThread(threadId: string): Ask[];
  /** Takes an ask back for good: an open one is withdrawn first (clients drop its banner), then the row goes. A retry of its reply uses it. */
  discard(id: string): void;
  /** Sets what answering an ask of origin `reply` does first; without it such an answer is refused (503). */
  onReplyAnswer(hook: ReplyAnswerHook): void;
  list(params: { state?: AskState | undefined }): Ask[];
  get(id: string): Ask;
  /** The ask once it is not open, or as it is after `waitSeconds` (or at its due time, when it lapses). */
  wait(params: { id: string; waitSeconds: number; signal?: AbortSignal }): Promise<Ask>;
  /** First answer wins. Only a registered app device answers (403 `forbidden` otherwise). */
  answer(params: {
    id: string;
    device: string;
    option?: string | undefined;
    text?: string | undefined;
  }): CloseResult;
  withdraw(params: { id: string; caller: string }): CloseResult;
  /** What came of a closed ask, shown on its card; 409 `bad_state` while it is open. */
  setOutcome(params: { id: string; text: string; tone: OutcomeTone }): Ask;
  /** Lapses the asks that are due and deletes those closed longer than the retention. */
  sweep(): { lapsed: number; purged: number };
  subscribe(listener: AskListener): () => void;
}

/** How often the sweeper lapses due asks (an ask read or answered after its time lapses at once). */
export const ASK_SWEEP_MS = 15_000;

export function createAskService(deps: {
  store: AskStore;
  devices: Pick<DeviceStore, "getDevice">;
  clock: Clock;
  newId?: () => string;
}): AskService {
  const { store, devices, clock, newId = () => crypto.randomUUID() } = deps;
  const listeners = new Set<AskListener>();
  let replyAnswer: ReplyAnswerHook | undefined;
  const now = () => clock.now().toISOString();

  const publish = (ask: Ask) => {
    for (const listener of Array.from(listeners)) {
      try {
        listener({ id: ask.id, state: ask.state });
      } catch (err) {
        log("events.listener_error", { ask_id: ask.id, error: String(err) });
      }
    }
  };

  const mustGet = (id: string) => {
    const ask = store.get(id);
    if (!ask) throw new MemoError("not_found", `ask ${id} not found`);
    return ask;
  };

  /** An open ask past its due time lapses on first sight, so no reader ever sees it open late. */
  const current = (ask: Ask): Ask => {
    if (ask.state !== "open" || ask.dueAt === null || ask.dueAt > now()) return ask;
    if (store.close({ id: ask.id, state: "lapsed", at: now() })) {
      const lapsed = mustGet(ask.id);
      log("ask.lapsed", { ask_id: ask.id, state: lapsed.state, caller: ask.caller });
      publish(lapsed);
      return lapsed;
    }
    return mustGet(ask.id);
  };

  const get = (id: string) => current(mustGet(id));

  const sameAnswer = (ask: Ask, answer: { option: string | null; text: string | null }) =>
    ask.answer !== null && ask.answer.option === answer.option && ask.answer.text === answer.text;

  const withdraw = ({ id, caller }: { id: string; caller: string }): CloseResult => {
    const ask = get(id);
    if (ask.state === "withdrawn") return { result: "same", ask };
    if (ask.state !== "open" || !store.close({ id, state: "withdrawn", at: now() })) {
      return { result: "closed", ask: mustGet(id) };
    }
    const withdrawn = mustGet(id);
    log("ask.withdrawn", { ask_id: id, state: withdrawn.state, caller });
    publish(withdrawn);
    return { result: "done", ask: withdrawn };
  };

  return {
    create({ caller, key, input, link }) {
      const request = normalizeAsk(input);
      const stored = store.findByKey({ caller, key });
      if (stored) {
        if (canonicalJson(stored.request) !== canonicalJson(request)) {
          throw new MemoError(
            "conflict",
            `key "${key}" already names another ask: send the same body to read it, or use a new key`,
          );
        }
        return { ask: current(stored), created: false };
      }
      assertFuture(request, clock.now());
      const ask: Ask = {
        id: newId(),
        origin: link ? "reply" : "api",
        link: link ?? null,
        caller,
        key,
        request,
        dueAt: dueAtOf(request),
        state: "open",
        createdAt: now(),
        closedAt: null,
        answer: null,
        outcome: null,
      };
      store.insert(ask);
      log("ask.created", {
        ask_id: ask.id,
        state: ask.state,
        caller,
        options: request.options.length,
        attachment: request.attachment !== null,
        origin: ask.origin,
      });
      publish(ask);
      return { ask, created: true };
    },

    forMemo(memoId) {
      const ask = store.findByMemo(memoId);
      return ask ? current(ask) : null;
    },

    openInThread(threadId) {
      return store
        .listOpenOfThread(threadId)
        .map(current)
        .filter((ask) => ask.state === "open");
    },

    discard(id) {
      const ask = store.get(id);
      if (!ask) return;
      withdraw({ id, caller: ask.caller });
      store.delete(id);
      log("ask.discarded", { ask_id: id });
    },

    onReplyAnswer(hook) {
      replyAnswer = hook;
    },

    list({ state }) {
      for (const id of store.listDue(now())) current(mustGet(id));
      return store.list({ state });
    },

    get,

    wait({ id, waitSeconds, signal }) {
      const ask = get(id);
      if (ask.state !== "open" || waitSeconds <= 0 || signal?.aborted) return Promise.resolve(ask);
      const untilDue =
        ask.dueAt === null ? Infinity : Date.parse(ask.dueAt) - clock.now().getTime();
      return new Promise((resolve) => {
        const finish = () => {
          unsubscribe();
          clearTimeout(timer);
          signal?.removeEventListener("abort", finish);
          // A purged ask cannot be read again; the one we hold is the last word on it.
          resolve(store.get(id) ? get(id) : ask);
        };
        const unsubscribe = subscribe((event) => {
          if (event.id === id && event.state !== "open") finish();
        });
        const timer = setTimeout(finish, Math.max(0, Math.min(waitSeconds * 1000, untilDue)));
        signal?.addEventListener("abort", finish, { once: true });
      });
    },

    answer({ id, device, option, text }) {
      if (!devices.getDevice(device)) {
        throw new MemoError(
          "forbidden",
          "only a registered app device answers an ask (POST /v1/devices/register): an agent token never answers its own question",
        );
      }
      const ask = get(id);
      const answer = normalizeAnswer(ask.request, { option, text });
      if (ask.state === "open") {
        // The next turn of the conversation first: when it cannot be created the ask stays open and the answer is refused.
        if (ask.origin === "reply") {
          if (!replyAnswer) throw new MemoError("unavailable", "replies are not configured");
          const chosen =
            answer.option === null ? null : ask.request.options.find((o) => o.id === answer.option);
          replyAnswer({
            ask,
            option: chosen ? { id: chosen.id, label: chosen.label } : null,
            text: answer.text,
            device,
          });
        }
        const at = now();
        if (store.close({ id, state: "answered", at, answer: { ...answer, device, at } })) {
          const answered = mustGet(id);
          log("ask.answered", { ask_id: id, state: answered.state, caller: device });
          publish(answered);
          return { result: "done", ask: answered };
        }
      }
      const standing = mustGet(id);
      if (standing.state !== "answered") return { result: "closed", ask: standing };
      return { result: sameAnswer(standing, answer) ? "same" : "conflict", ask: standing };
    },

    withdraw,

    setOutcome({ id, text, tone }) {
      const ask = get(id);
      if (ask.state === "open" || !store.setOutcome({ id, outcome: { text, tone, at: now() } })) {
        throw new MemoError(
          "bad_state",
          `ask ${id} is still open: report an outcome once it is answered, lapsed or withdrawn`,
        );
      }
      const updated = mustGet(id);
      log("ask.outcome", { ask_id: id, state: updated.state, tone });
      publish(updated);
      return updated;
    },

    sweep() {
      const due = store.listDue(now());
      for (const id of due) current(mustGet(id));
      // A reply ask whose memo was deleted, expired or purged is withdrawn: nothing is left to answer it into.
      for (const id of store.listOrphanedReplyAsks()) withdraw({ id, caller: "sweep" });
      const purged = store.purgeClosedBefore(
        new Date(clock.now().getTime() - ASK_RETENTION_MS).toISOString(),
      );
      if (purged > 0) log("ask.purged", { count: purged });
      return { lapsed: due.length, purged };
    },

    subscribe,
  };

  function subscribe(listener: AskListener) {
    listeners.add(listener);
    return () => {
      listeners.delete(listener);
    };
  }
}

/** Runs `sweep` on boot and every `intervalMs`; a failed pass is a log line and the next tick tries again. */
export function createAskSweeper(params: { asks: AskService; intervalMs?: number }) {
  const { asks, intervalMs = ASK_SWEEP_MS } = params;
  let timer: ReturnType<typeof setInterval> | undefined;
  const pass = () => {
    try {
      asks.sweep();
    } catch (err) {
      log("ask.sweep_failed", { error: String(err) });
    }
  };
  return {
    start() {
      if (timer) return;
      pass();
      timer = setInterval(pass, intervalMs);
    },
    stop() {
      if (timer) clearInterval(timer);
      timer = undefined;
    },
  };
}
