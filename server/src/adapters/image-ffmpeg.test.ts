import { describe, expect, it } from "bun:test";
import { imageSize, sniffImageType } from "../media/sniff.js";
import { contains, drawImage, WEBP, withExif } from "../media/test-support.js";
import {
  createFfmpegImageNormalizer,
  ffmpegImageNormalizer,
  MAX_SIDE,
  TARGET_BYTES,
} from "./image-ffmpeg.js";

const normalize = (bytes: Uint8Array) => ffmpegImageNormalizer.normalize(bytes);

describe("ffmpegImageNormalizer", () => {
  it("stores a PNG without transparency as a JPEG, and a JPEG as a JPEG", async () => {
    for (const format of ["png", "jpg"] as const) {
      const out = await normalize(drawImage({ format, width: 300, height: 200 }));
      expect(out).toMatchObject({ type: "image/jpeg", width: 300, height: 200 });
      expect(sniffImageType(out.bytes)).toBe("image/jpeg");
      expect(imageSize(out.bytes, "image/jpeg")).toEqual({ width: 300, height: 200 });
    }
  });

  it("keeps the transparency of a PNG by keeping a PNG", async () => {
    const out = await normalize(drawImage({ format: "png", width: 64, height: 48, alpha: true }));
    expect(out).toMatchObject({ type: "image/png", width: 64, height: 48 });
    expect(sniffImageType(out.bytes)).toBe("image/png");
  });

  it("reads a WebP", async () => {
    const out = await normalize(WEBP);
    expect(out).toMatchObject({ width: 1, height: 1 });
    expect(["image/jpeg", "image/png"]).toContain(out.type);
  });

  it("scales the long side down to 1600 px, in either direction, and never up", async () => {
    const wide = await normalize(drawImage({ format: "png", width: 3200, height: 1000 }));
    expect([wide.width, wide.height]).toEqual([MAX_SIDE, 500]);
    const tall = await normalize(drawImage({ format: "jpg", width: 900, height: 2700 }));
    expect([tall.width, tall.height]).toEqual([533, MAX_SIDE]);
    const small = await normalize(drawImage({ format: "png", width: 100, height: 50 }));
    expect([small.width, small.height]).toEqual([100, 50]);
  });

  it("brings a photo-like image of 2400 px under about 600 KB", async () => {
    const source = drawImage({ format: "jpg", width: 2400, height: 1600, noise: true });
    expect(source.byteLength).toBeGreaterThan(TARGET_BYTES);
    const out = await normalize(source);
    expect(out.bytes.byteLength).toBeLessThanOrEqual(TARGET_BYTES);
    expect(out.width).toBeLessThanOrEqual(MAX_SIDE);
  });

  it("removes the EXIF block with its GPS data, and turns the picture upright first", async () => {
    const tagged = withExif(drawImage({ format: "jpg", width: 80, height: 40 }), 6);
    expect(contains(tagged, "Exif")).toBe(true);
    const out = await normalize(tagged);
    expect(contains(out.bytes, "Exif")).toBe(false);
    expect(Buffer.from(out.bytes).includes(Buffer.from([0xff, 0xe1]))).toBe(false);
    // Orientation 6 means "rotate 90 degrees clockwise to view": a 80x40 frame is upright at 40x80.
    expect([out.width, out.height]).toEqual([40, 80]);
  });

  it("answers unavailable, not bad_request, when the hang guard kills the run", async () => {
    const slow = createFfmpegImageNormalizer({ hangGuardMs: 1 });
    const image = drawImage({ format: "png", width: 300, height: 200 });
    await expect(slow.normalize(image)).rejects.toMatchObject({ code: "unavailable" });
  });

  it("refuses bytes that look like an image but do not decode", async () => {
    const broken = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3, 4, 5]);
    await expect(normalize(broken)).rejects.toMatchObject({ code: "bad_request" });
    await expect(normalize(new TextEncoder().encode("not an image at all"))).rejects.toMatchObject({
      code: "bad_request",
    });
  });
});
