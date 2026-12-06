import type { AudioStore } from "../ports/audio.js";
import type { Clock } from "../ports/clock.js";
import { log } from "../telemetry/log.js";
import { isAudioExpired } from "./memo.js";
import type { MemoStore } from "./store.js";

export interface AudioRetention {
  /** A memo just reached `notified`: its audio is not needed any more. A failure is logged, the next `sweep` retries. */
  release(id: string): Promise<void>;
  /**
   * Removes the audio of every live memo that is `notified` or failed `FAILED_AUDIO_KEPT_MS` ago (`isAudioExpired`);
   * rows stay. Logs `memo.audio_swept` with the count and bytes when it removed anything.
   */
  sweep(): Promise<{ memos: number; bytes: number }>;
}

export function createAudioRetention(deps: {
  store: MemoStore;
  audio: AudioStore;
  clock: Clock;
}): AudioRetention {
  const { store, audio, clock } = deps;

  return {
    async release(id) {
      try {
        const bytes = await audio.remove(id);
        if (bytes > 0) log("memo.audio_released", { memo_id: id, bytes });
      } catch (err) {
        log("memo.audio_release_failed", { memo_id: id, error: String(err) });
      }
    },

    async sweep() {
      const nowMs = clock.now().getTime();
      let memos = 0;
      let bytes = 0;
      for (const id of await audio.ids()) {
        const memo = store.getMemo(id);
        if (!memo || !isAudioExpired({ memo, nowMs })) continue;
        try {
          bytes += await audio.remove(id);
          memos += 1;
        } catch (err) {
          log("memo.audio_release_failed", { memo_id: id, error: String(err) });
        }
      }
      if (memos > 0) log("memo.audio_swept", { memos, bytes });
      return { memos, bytes };
    },
  };
}
