import { Database } from "bun:sqlite";
import { createSqliteMemoStore } from "../adapters/sqlite.js";
import { bytesRecording, type AudioStore } from "../ports/audio.js";
import { manualClock } from "basalt-server/test";
import type { Clock } from "../ports/clock.js";
import type { Memo, MemoState, Step } from "./memo.js";
import { createPresets, parsePresets } from "./presets.js";
import type { MemoStore } from "./store.js";

export { fakeFactoryArtifacts, type FakeFactoryArtifacts } from "../ports/fakes.js";

/** Three presets in the shape a deployment configures: a default and two stronger ones. Provider and model names are placeholders. */
export const TEST_PRESETS_JSON = JSON.stringify([
  {
    id: "standard",
    label: "Standard",
    detail: "Fast, for everyday memos",
    provider: "gateway",
    model: "small-model",
    effort: "high",
    default: true,
  },
  {
    id: "smart",
    label: "Smart",
    detail: "A stronger model",
    provider: "gateway",
    model: "large-model",
    effort: "medium",
  },
  {
    id: "thorough",
    label: "Thorough",
    detail: "The stronger model, thinking longer",
    provider: "gateway",
    model: "large-model",
    effort: "high",
  },
]);
export const testPresets = () => createPresets(parsePresets(TEST_PRESETS_JSON) ?? []);

export interface FakeAudio extends AudioStore {
  files: Map<string, Uint8Array>;
  combined: Map<string, Uint8Array>;
}

const key = ({ id, index }: { id: string; index: number }) => `${id}/${index}`;

export function fakeAudio(): FakeAudio {
  const files = new Map<string, Uint8Array>();
  const combined = new Map<string, Uint8Array>();
  return {
    files,
    combined,
    async put({ id, index, bytes }) {
      files.set(key({ id, index }), bytes);
    },
    path: (params) => `/fake/${key(params)}.m4a`,
    async removeSegment(params) {
      files.delete(key(params));
    },
    async remove(id) {
      let freed = combined.get(id)?.byteLength ?? 0;
      for (const [k, bytes] of Array.from(files)) {
        if (!k.startsWith(`${id}/`)) continue;
        freed += bytes.byteLength;
        files.delete(k);
      }
      combined.delete(id);
      return freed;
    },
    async has(id) {
      return combined.has(id) || Array.from(files.keys()).some((k) => k.startsWith(`${id}/`));
    },
    async ids() {
      const fromFiles = Array.from(files.keys(), (k) => k.slice(0, k.indexOf("/")));
      return [...new Set([...fromFiles, ...combined.keys()])];
    },
    async readCombined(id) {
      const bytes = combined.get(id);
      return bytes ? bytesRecording(bytes) : null;
    },
    async putCombined({ id, bytes }) {
      combined.set(id, bytes);
    },
  };
}

const backing = new WeakMap<MemoStore, { db: Database; clock: Clock }>();

/** A sqlite store over `db` that `transition` and `markFailed` can reach; production code has no raw state writes. */
export function sqliteTestStore(params: { db: Database; clock: Clock }): MemoStore {
  const store = createSqliteMemoStore(params);
  backing.set(store, params);
  return store;
}

export function testStore() {
  const clock = manualClock("2026-01-01T00:00:00.000Z");
  const db = new Database(":memory:");
  return { db, clock, store: sqliteTestStore({ db, clock }) };
}

/** Compare-and-set on state, written straight to the database: false when the memo is not in `from`. */
export function transition(
  store: MemoStore,
  { id, from, to }: { id: string; from: MemoState; to: MemoState },
): boolean {
  const owner = backing.get(store);
  if (!owner) throw new Error("transition needs a store from sqliteTestStore");
  const result = owner.db
    .query("UPDATE memos SET state = ?, updated_at = ? WHERE id = ? AND state = ?")
    .run(to, owner.clock.now().toISOString(), id, from);
  return result.changes === 1;
}

/** Fails a step from the memo's current state. */
export function markFailed(store: MemoStore, params: { id: string; step: Step; error: string }) {
  const memo = store.getMemo(params.id);
  if (!memo) throw new Error(`memo ${params.id} not found`);
  return store.markStepFailed({ ...params, from: memo.state });
}

const PATH: MemoState[] = ["received", "transcribed", "acted", "summarized", "notified"];

/** Creates a memo and walks it through the happy-path states up to `state`. */
export function seedMemo(store: MemoStore, state: MemoState = "receiving", device = "iphone") {
  const id = crypto.randomUUID();
  const { memo } = store.createMemo({
    id,
    mode: "auto",
    device,
    startedAt: "2026-01-01T00:00:00.000Z",
  });
  const target = PATH.indexOf(state);
  if (target >= 0) store.markReceived({ id, segmentCount: 1 });
  for (let i = 1; i <= target; i++) {
    transition(store, { id, from: PATH[i - 1] as MemoState, to: PATH[i] as MemoState });
  }
  return store.getMemo(memo.id) as Memo;
}

/**
 * A memo as the store held it before Hermes decided: parked at `needs_route` (rows from before the migration are `failed(act)`
 * now, but a `done` one stays parked). Nothing writes this state any more, so the test moves the memo there directly.
 */
export function legacyParkedMemo(store: MemoStore, transcript = "kauf bitte Milch") {
  const memo = seedMemo(store, "transcribed");
  store.completeStep({
    id: memo.id,
    step: "transcribe",
    from: "transcribed",
    to: "transcribed",
    patch: { transcript },
  });
  transition(store, { id: memo.id, from: "transcribed", to: "needs_route" });
  return memo.id;
}

export function deferred<T = void>() {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

/** Runs `fn` with `console.log` captured as parsed JSON log lines (restored afterwards). */
export async function captureLogs<T>(fn: () => Promise<T>) {
  const lines: Record<string, unknown>[] = [];
  // telemetry/log.ts writes through console.log, so that is the sink to intercept.
  /* eslint-disable no-console */
  const original = console.log;
  console.log = (line: unknown) => {
    lines.push(JSON.parse(String(line)) as Record<string, unknown>);
  };
  try {
    return { result: await fn(), lines };
  } finally {
    console.log = original;
  }
  /* eslint-enable no-console */
}
