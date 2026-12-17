/** What the server keeps of an uploaded image: always a JPEG or a PNG, at most 1600 px on the long side. */
export type ImageType = "image/jpeg" | "image/png";

export interface StoredImage {
  type: ImageType;
  bytes: Uint8Array;
}

/** Normalised uploads, one file per image id (a 32-character hex digest of the bytes that were sent). */
export interface ImageStore {
  put(params: { id: string; type: ImageType; bytes: Uint8Array }): Promise<void>;
  /** Null when there is no such image (or the id cannot name one); any other failure rejects. */
  get(id: string): Promise<StoredImage | null>;
  /** Makes the image count as uploaded now and clears its `referenced` mark; false when there is none. */
  touch(id: string): Promise<boolean>;
  /** Records that a document referred to the image: from then on the sweep deletes it with its last referrer. */
  markReferenced(id: string): Promise<void>;
  /** Every image, with when it was last uploaded (epoch ms) and whether a sweep saw a document refer to it. */
  list(): Promise<{ id: string; storedAt: number; referenced: boolean }[]>;
  /** Deletes the image; an unknown id is a no-op. */
  remove(id: string): Promise<void>;
}

/** A stored copy as a `data:` URL: the one encoding of a picture on its way to Hermes, whose size the turn's cap is checked against. */
export function dataUrlOf(image: StoredImage): string {
  return `data:${image.type};base64,${Buffer.from(image.bytes).toString("base64")}`;
}

/** The normalised copy of an upload. */
export interface NormalizedImage {
  type: ImageType;
  bytes: Uint8Array;
  width: number;
  height: number;
}

/** Turns a PNG, JPEG or WebP into the stored form: at most 1600 px on the long side, about 600 KB, no metadata. */
export interface ImageNormalizer {
  /** Rejects with a `MemoError` `bad_request` for bytes that do not decode or are too large in pixels. */
  normalize(bytes: Uint8Array): Promise<NormalizedImage>;
}
