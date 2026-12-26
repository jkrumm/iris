import { createHash } from "node:crypto";
import {
  bytesRecording,
  type AudioCombiner,
  type AudioStore,
  type Recording,
} from "../ports/audio.js";
import type { Images } from "../media/images.js";
import type { AssetStore } from "../ports/assets.js";
import type { Speaker, SpeechCache } from "../ports/speaker.js";
import { log } from "../telemetry/log.js";
import { configured, MemoError } from "./errors.js";
import { isTyped } from "./memo.js";
import { artifactContentType } from "./reply-artifacts.js";
import { speechText, type SpeechVariant } from "./speech-text.js";
import type { MemoStore } from "./store.js";

const ASSET_TYPES = { svg: "image/svg+xml", png: "image/png" } as const;

/** What a memo can be played back as: its recording (for the scrubber) and its spoken result; plus its rendered reply blocks. */
export interface MemoMedia {
  /** The concatenated recording, built on first use and then read from disk. */
  recording(id: string): Promise<Recording>;
  /**
   * mp3 of the speech-ready text of the answer (`speechText`: the default `speechVariant` when none is named, else the
   * `summary` line or the `full` reply); synthesized once per variant text and then read from disk.
   */
  speech(id: string, variant?: SpeechVariant): Promise<Uint8Array>;
  /**
   * One rendered file of the memo's reply (a Mermaid block as svg or png, a document, a show spec), with its media type. A document's
   * `iris-image:` references are served as `data:` URLs; `inlined` says it had any, so its bytes can change under the same id.
   */
  asset(
    id: string,
    assetId: string,
  ): Promise<{ bytes: Uint8Array; type: string; inlined: boolean }>;
  /** The stored copy of the memo's `index`th picture (`Memo.images`), with its media type; `not_found` for an index the memo has none at. */
  image(id: string, index: number): Promise<{ bytes: Uint8Array; type: string }>;
}

/** Concurrent callers of one key share a single run, so a burst of requests pays for one concat or one TTS call. */
function createSingleFlight() {
  const running = new Map<string, Promise<unknown>>();
  return <T>(key: string, work: () => Promise<T>): Promise<T> => {
    const existing = running.get(key);
    if (existing) return existing as Promise<T>;
    const run = work().finally(() => running.delete(key));
    running.set(key, run);
    return run;
  };
}

export function createMemoMedia(deps: {
  store: MemoStore;
  audio: AudioStore;
  combiner: AudioCombiner;
  /** Unset when no audio-gateway is configured; `speech` then answers `unavailable`. */
  speaker?: Speaker | undefined;
  speechCache: SpeechCache;
  assets: AssetStore;
  /** Unset: documents are served with their `iris-image:` references as they are. */
  images?: Images | undefined;
}): MemoMedia {
  const { store, audio, combiner, speaker, speechCache, assets, images } = deps;
  const once = createSingleFlight();

  /** Like the other live-only routes, a soft-deleted memo is `bad_state`: its files are on their way out. */
  const mustGet = (id: string) => {
    const memo = store.getMemo(id);
    if (!memo) throw new MemoError("not_found", `memo ${id} not found`);
    if (memo.deletedAt !== null) throw new MemoError("bad_state", `memo ${id} is deleted`);
    return memo;
  };

  return {
    async recording(id) {
      const memo = mustGet(id);
      if (memo.state === "receiving") {
        throw new MemoError("bad_state", `memo ${id} is still receiving segments`);
      }
      if (isTyped(memo)) {
        throw new MemoError("bad_state", `memo ${id} was typed, it has no recording`);
      }
      return once(`recording/${id}`, async () => {
        const cached = await audio.readCombined(id);
        if (cached) return cached;
        // Audio is not kept once a memo is notified, nor for long once it failed (`audio-retention.ts`), and a retry of such a
        // memo runs on without it: there is nothing left to combine.
        const mayLackAudio =
          memo.state === "notified" || memo.state === "failed" || memo.transcript !== null;
        if (mayLackAudio && !(await audio.has(id))) {
          throw new MemoError("not_found", `memo ${id} has no audio any more`);
        }
        const segmentPaths = store
          .listSegmentIndices(id)
          .filter((index) => memo.segmentCount === null || index < memo.segmentCount)
          .toSorted((a, b) => a - b)
          .map((index) => audio.path({ id, index }));
        const bytes = await combiner.combine(segmentPaths);
        await audio.putCombined({ id, bytes });
        log("memo.recording_combined", { memo_id: id, segments: segmentPaths.length });
        return (await audio.readCombined(id)) ?? bytesRecording(bytes);
      });
    },

    async speech(id, variant) {
      const memo = mustGet(id);
      if (!speaker) throw new MemoError("unavailable", "speech is not configured");
      // Derived on every call, never stored: a retry that changes the reply changes the text and so the cache key.
      const text = speechText(
        { reply: memo.replyText, spoken: memo.summary?.spoken ?? null },
        variant,
      );
      if (!text)
        throw new MemoError("bad_state", `memo ${id} has no summary or reply to speak yet`);
      // Keyed like the cache (id + variant + text): a caller must not join a synthesis of other text or into another entry.
      const textHash = createHash("sha256").update(text).digest("hex");
      return once(`speech/${id}/${variant ?? "default"}/${textHash}`, async () => {
        const cached = await speechCache.get({ memoId: id, variant, text });
        if (cached) return cached;
        const { bytes } = await speaker.speak({ memoId: id, text });
        await speechCache.put({ memoId: id, variant, text, bytes });
        return bytes;
      });
    },

    async image(id, index) {
      const memo = mustGet(id);
      const ref = memo.images[index];
      if (!ref) throw new MemoError("not_found", `memo ${id} has no image ${index}`);
      const stored = await configured(images, "uploads").read(ref.id);
      if (!stored) throw new MemoError("not_found", `memo ${id} has no image ${index}`);
      return { bytes: stored.bytes, type: stored.type };
    },

    async asset(id, assetId) {
      mustGet(id);
      const meta = store.getReplyAsset(id, assetId);
      const artifact = meta ? null : store.getReplyArtifact(id, assetId);
      const type = meta ? ASSET_TYPES[meta.format] : artifact && artifactContentType(artifact);
      const bytes = type ? await assets.read({ memoId: id, assetId }) : null;
      if (!type || !bytes) throw new MemoError("not_found", `memo ${id} has no asset ${assetId}`);
      if (!images || artifact?.kind !== "doc") return { bytes, type, inlined: false };
      const doc = await images.inline({
        text: new TextDecoder().decode(bytes),
        format: artifact.format === "html" ? "html" : "markdown",
      });
      if (doc.refs === 0) return { bytes, type, inlined: false };
      return { bytes: new TextEncoder().encode(doc.text), type, inlined: true };
    },
  };
}
