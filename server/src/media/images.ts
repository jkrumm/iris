import { createHash } from "node:crypto";
import { MemoError } from "../memo/errors.js";
import type { Clock } from "../ports/clock.js";
import type { ImageNormalizer, ImageStore } from "../ports/images.js";
import { log } from "../telemetry/log.js";
import { createKeyedQueue } from "../memo/keyed-queue.js";
import { imageIds, inlineImages, type DocFormat } from "./inline.js";
import { imageSize, sniffImageType } from "./sniff.js";

/** The most bytes an upload may carry. */
export const MAX_UPLOAD_BYTES = 10 * 1024 * 1024;

/** An image nothing refers to is deleted this long after it was uploaded. */
export const UNREFERENCED_GRACE_MS = 24 * 60 * 60 * 1000;

export const IMAGE_REF_PREFIX = "iris-image:";

export interface Images {
  /** Stores the normalised copy of a PNG, JPEG or WebP and returns the reference a document uses; the same bytes give the same one. */
  upload(bytes: Uint8Array): Promise<{ ref: string; width: number; height: number }>;
  /** The document with its image references replaced by `data:` URLs (see `inlineImages`); `refs` is how many it found. */
  inline(params: { text: string; format: DocFormat }): Promise<{ text: string; refs: number }>;
  /**
   * Deletes the images no document refers to: those a sweep saw referred to before (the last referrer is gone) and those never
   * referred to that are `UNREFERENCED_GRACE_MS` old. The documents are the asks, the pins and the memos' reply documents
   * (`referrers`). Never throws on one image: it is logged and left to the next pass.
   */
  sweep(): Promise<{ removed: number; kept: number }>;
}

export function createImages(deps: {
  store: ImageStore;
  normalizer: ImageNormalizer;
  clock: Clock;
  /** The texts of every document that may carry an image reference. */
  referrers: () => Promise<Iterable<string>>;
}): Images {
  const { store, normalizer, clock, referrers } = deps;
  // ffmpeg decodes one picture at a time: a burst of uploads queues instead of starving the pipeline's own ffmpeg runs.
  const queue = createKeyedQueue();

  const dataUrl = async (id: string) => {
    const image = await store.get(id);
    if (!image) return null;
    return `data:${image.type};base64,${Buffer.from(image.bytes).toString("base64")}`;
  };

  return {
    async upload(bytes) {
      if (sniffImageType(bytes) === null) {
        throw new MemoError("bad_request", "the body is not a PNG, JPEG or WebP image");
      }
      const id = createHash("sha256").update(bytes).digest("hex").slice(0, 32);
      const ref = `${IMAGE_REF_PREFIX}${id}`;
      const known = await store.get(id);
      if (known && (await store.touch(id))) {
        const size = imageSize(known.bytes, known.type);
        if (size) return { ref, ...size };
      }
      return queue("normalize", async () => {
        const image = await normalizer.normalize(bytes);
        await store.put({ id, type: image.type, bytes: image.bytes });
        log("image.stored", {
          image_id: id,
          bytes: image.bytes.byteLength,
          width: image.width,
          height: image.height,
        });
        return { ref, width: image.width, height: image.height };
      });
    },

    inline: ({ text, format }) => inlineImages({ text, format, load: dataUrl }),

    async sweep() {
      const images = await store.list();
      if (images.length === 0) return { removed: 0, kept: 0 };
      const referenced = new Set<string>();
      for (const text of await referrers()) for (const id of imageIds(text)) referenced.add(id);
      const cutoff = clock.now().getTime() - UNREFERENCED_GRACE_MS;
      let removed = 0;
      for (const image of images) {
        try {
          if (referenced.has(image.id)) {
            if (!image.referenced) await store.markReferenced(image.id);
          } else if (image.referenced || image.storedAt <= cutoff) {
            await store.remove(image.id);
            removed++;
            log("image.removed", { image_id: image.id, was_referenced: image.referenced });
          }
        } catch (err) {
          log("image.sweep_failed", { image_id: image.id, error: String(err) });
        }
      }
      return { removed, kept: images.length - removed };
    },
  };
}
