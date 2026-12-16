import { readFileSync, rmSync } from "node:fs";

// Real image bytes for tests: ffmpeg draws them (it is a requirement of the server), a few are written out by hand.

export type DrawFormat = "png" | "jpg";

/** A picture of the given size; `noise` makes it hard to compress, `alpha` gives it a half-transparent layer (PNG only). */
export function drawImage(params: {
  format: DrawFormat;
  width: number;
  height: number;
  noise?: boolean;
  alpha?: boolean;
}): Uint8Array {
  const { format, width, height, noise = false, alpha = false } = params;
  const source = alpha
    ? `color=c=red@0.5:s=${width}x${height},format=rgba`
    : `testsrc=size=${width}x${height}`;
  const filter = noise ? ["-vf", "noise=alls=100:allf=t"] : [];
  const out = `/tmp/iris-test-${crypto.randomUUID()}.${format}`;
  const run = Bun.spawnSync([
    "ffmpeg",
    "-v",
    "error",
    "-y",
    "-f",
    "lavfi",
    "-i",
    source,
    ...filter,
    "-frames:v",
    "1",
    out,
  ]);
  if (run.exitCode !== 0)
    throw new Error(`ffmpeg could not draw an image: ${run.stderr.toString()}`);
  const bytes = new Uint8Array(readFileSync(out));
  rmSync(out, { force: true });
  return bytes;
}

/** A one-pixel lossless WebP. */
export const WEBP = Uint8Array.from(atob("UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA=="), (c) =>
  c.charCodeAt(0),
);

/**
 * The JPEG with an EXIF segment right after its start marker: an orientation (`orientation`, 1..8) and a GPS block, the two things
 * a phone photo carries that must not survive an upload.
 */
export function withExif(jpeg: Uint8Array, orientation: number): Uint8Array {
  const tiff = new Uint8Array(56);
  const view = new DataView(tiff.buffer);
  tiff.set([0x4d, 0x4d], 0); // big endian
  view.setUint16(2, 0x002a);
  view.setUint32(4, 8);
  view.setUint16(8, 2); // IFD0: orientation, pointer to the GPS block
  view.setUint16(10, 0x0112);
  view.setUint16(12, 3);
  view.setUint32(14, 1);
  view.setUint16(18, orientation);
  view.setUint16(22, 0x8825);
  view.setUint16(24, 4);
  view.setUint32(26, 1);
  view.setUint32(30, 38);
  view.setUint32(34, 0);
  view.setUint16(38, 1); // GPS IFD: latitude reference
  view.setUint16(40, 0x0001);
  view.setUint16(42, 2);
  view.setUint32(44, 2);
  tiff.set([0x4e, 0x00], 48);
  const body = new Uint8Array([...new TextEncoder().encode("Exif\0\0"), ...tiff]);
  const segment = new Uint8Array(4 + body.length);
  segment.set([0xff, 0xe1]);
  new DataView(segment.buffer).setUint16(2, body.length + 2);
  segment.set(body, 4);
  return new Uint8Array([...jpeg.slice(0, 2), ...segment, ...jpeg.slice(2)]);
}

export const contains = (bytes: Uint8Array, text: string) =>
  Buffer.from(bytes).includes(Buffer.from(text, "latin1"));
