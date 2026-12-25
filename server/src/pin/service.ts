import { MemoError } from "../memo/errors.js";
import type { Clock } from "../ports/clock.js";
import { log } from "../telemetry/log.js";
import { getActiveSpan } from "../telemetry/trace.js";
import { canonicalJson } from "../ask/ask.js";
import {
  contentBytes,
  isStale,
  MAX_PINS,
  normalizePin,
  type Pin,
  type PinInput,
  type PinView,
} from "./pin.js";
import type { PinStore } from "./store.js";

/** `pin.updated` on the event stream: a pin was created, replaced or deleted (not when only `checkedAt` moved). */
export interface PinEvent {
  key: string;
}
export type PinListener = (event: PinEvent) => void;

export interface PinService {
  /** 201 `created`; 200 `replaced` (the body changed) or `same` (only `checkedAt` moved, no event). */
  put(params: { key: string; input: PinInput }): {
    pin: PinView;
    result: "created" | "replaced" | "same";
  };
  list(): PinView[];
  get(key: string): PinView;
  delete(key: string): void;
  subscribe(listener: PinListener): () => void;
}

export function createPinService(deps: {
  store: PinStore;
  clock: Clock;
  limit?: number;
}): PinService {
  const { store, clock, limit = MAX_PINS } = deps;
  const listeners = new Set<PinListener>();
  const now = () => clock.now().toISOString();

  const view = (pin: Pin): PinView => ({ ...pin, stale: isStale(pin, clock.now()) });

  const mustGet = (key: string) => {
    const pin = store.get(key);
    if (!pin) throw new MemoError("not_found", `pin ${key} not found`);
    return pin;
  };

  const publish = (key: string) => {
    for (const listener of Array.from(listeners)) {
      try {
        listener({ key });
      } catch (err) {
        log("events.listener_error", { pin_key: key, error: String(err) });
      }
    }
  };

  return {
    put({ key, input }) {
      const request = normalizePin(input);
      const stored = store.get(key);
      const at = now();
      const bytes = contentBytes(request.content);
      // A put is repeated all day, so it is told on the request span rather than in a line of its own.
      const onSpan = (result: "created" | "replaced" | "same") =>
        getActiveSpan().setAttributes({ pin_key: key, pin_result: result, pin_bytes: bytes });
      if (!stored) {
        if (store.count() >= limit) {
          throw new MemoError(
            "conflict",
            `at most ${limit} pins: delete one (DELETE /v1/pins/:key) before pinning a new key`,
          );
        }
        store.insert({ key, request, createdAt: at, updatedAt: at, checkedAt: at });
        log("pin.created", { pin_key: key, bytes });
        onSpan("created");
        publish(key);
        return { pin: view(mustGet(key)), result: "created" };
      }
      if (canonicalJson(stored.request) === canonicalJson(request)) {
        store.touch({ key, at });
        onSpan("same");
        return { pin: view(mustGet(key)), result: "same" };
      }
      store.replace({ key, request, at });
      onSpan("replaced");
      publish(key);
      return { pin: view(mustGet(key)), result: "replaced" };
    },

    list: () => store.list().map(view),

    get: (key) => view(mustGet(key)),

    delete(key) {
      if (!store.delete(key)) throw new MemoError("not_found", `pin ${key} not found`);
      log("pin.deleted", { pin_key: key });
      publish(key);
    },

    subscribe(listener) {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
  };
}
