import type { Images } from "../media/images.js";
import type { AssetStore } from "../ports/assets.js";
import type { AudioStore } from "../ports/audio.js";
import type { Clock } from "../ports/clock.js";
import type { SpeechCache } from "../ports/speaker.js";
import { log } from "../telemetry/log.js";
import type { AudioRetention } from "./audio-retention.js";
import { MEMO_RETENTION_MS, PURGE_AFTER_MS, TOPIC_GRACE_MS } from "./memo.js";
import type { MemoStore } from "./store.js";

/** How often the sweeper looks for soft-deleted memos past their undo window. */
const PURGE_SWEEP_MS = 60_000;

/** How often a pass also sweeps the uploaded images (it reads every document), besides the passes that purged a memo. */
const IMAGE_SWEEP_MS = 10 * 60_000;

/** The sweeper's repeating timer: `every` runs `tick` each `ms` until the returned function is called. */
export interface PurgeTimer {
  every(ms: number, tick: () => void): () => void;
}

const systemTimer: PurgeTimer = {
  every(ms, tick) {
    const id = setInterval(tick, ms);
    return () => clearInterval(id);
  },
};

export interface Purger {
  /** One pass: memos past `MEMO_RETENTION_MS` are soft-deleted, then every memo deleted at least `PURGE_AFTER_MS` ago loses its files, then its rows. Returns the purged ids. */
  sweep(): Promise<string[]>;
  /** Sweeps now and then every `PURGE_SWEEP_MS`; a second call is a no-op. */
  start(): void;
  /** Stops the timer; a sweep in flight keeps running, `idle()` waits for it. */
  stop(): void;
  idle(): Promise<void>;
}

/**
 * A pass ends with the image sweep (`images.sweep`, which deletes the uploads no document refers to any more) when it purged a memo
 * or the last one was `IMAGE_SWEEP_MS` ago; its failure is logged (`memo.image_sweep_failed`) and never fails the pass.
 *
 * Removes a memo's audio (segments and the combined recording), speech and reply asset files first and its rows only once the
 * files are gone, so a failed removal leaves the memo to the next pass instead of orphaning files nothing points at.
 * A failure per memo is logged (`memo.purge_failed`) and never stops the rest of the sweep; a pass that cannot even list
 * the memos rejects `sweep()`, and the timer logs it as `memo.sweep_failed`.
 */
export function createPurger(deps: {
  store: MemoStore;
  audio: AudioStore;
  speechCache: SpeechCache;
  assets: AssetStore;
  /** Its `sweep` runs at the start of every pass: audio of memos that are done, or failed long ago, goes with the pass. */
  retention: AudioRetention;
  clock: Clock;
  /** Unset: no uploaded images to sweep. */
  images?: Pick<Images, "sweep"> | undefined;
  intervalMs?: number | undefined;
  /** Unset: the process timer. Tests inject one they fire by hand. */
  timer?: PurgeTimer | undefined;
}): Purger {
  const {
    store,
    audio,
    speechCache,
    assets,
    retention,
    images,
    clock,
    intervalMs = PURGE_SWEEP_MS,
    timer = systemTimer,
  } = deps;
  let lastImageSweep = Number.NEGATIVE_INFINITY;
  let cancelTick: (() => void) | undefined;
  let running: Promise<string[]> | undefined;

  async function run(): Promise<string[]> {
    await retention
      .sweep()
      .catch((err: unknown) => log("memo.audio_sweep_failed", { error: String(err) }));
    const nowMs = clock.now().getTime();
    // Memos past retention are soft-deleted with the undo window already over, so the loop below removes them in this pass.
    const expiredAt = new Date(nowMs - PURGE_AFTER_MS).toISOString();
    const expired = store.listExpired(
      new Date(nowMs - MEMO_RETENTION_MS).toISOString(),
      new Date(nowMs - TOPIC_GRACE_MS).toISOString(),
    );
    for (const id of expired) {
      try {
        if (store.markDeleted({ id, at: expiredAt })) log("memo.expired", { memo_id: id });
      } catch (err) {
        log("memo.purge_failed", { memo_id: id, error: String(err) });
      }
    }
    const cutoff = expiredAt;
    const purged: string[] = [];
    for (const id of store.listPurgeable(cutoff)) {
      try {
        await Promise.all([audio.remove(id), speechCache.remove(id), assets.removeAll(id)]);
        if (store.purge(id)) {
          purged.push(id);
          log("memo.purged", { memo_id: id });
        }
      } catch (err) {
        log("memo.purge_failed", { memo_id: id, error: String(err) });
      }
    }
    if (images && (purged.length > 0 || nowMs - lastImageSweep >= IMAGE_SWEEP_MS)) {
      lastImageSweep = nowMs;
      await images
        .sweep()
        .catch((err: unknown) => log("memo.image_sweep_failed", { error: String(err) }));
    }
    return purged;
  }

  // Passes never overlap: a caller during a pass waits for it.
  const sweep = () => {
    running ??= run().finally(() => {
      running = undefined;
    });
    return running;
  };
  // The timer has no caller to reject to: a failed pass (the listing itself threw) is logged and the next tick tries again.
  const quietSweep = () =>
    void sweep().catch((err: unknown) => log("memo.sweep_failed", { error: String(err) }));

  return {
    sweep,
    start() {
      if (cancelTick) return;
      quietSweep();
      cancelTick = timer.every(intervalMs, quietSweep);
    },
    stop() {
      cancelTick?.();
      cancelTick = undefined;
    },
    async idle() {
      await running?.catch(() => undefined);
    },
  };
}
