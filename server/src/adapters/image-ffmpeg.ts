import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { MemoError } from "../memo/errors.js";
import { imageSize } from "../media/sniff.js";
import type { ImageNormalizer, ImageType, NormalizedImage } from "../ports/images.js";

/** The long side of a stored image, in pixels. */
export const MAX_SIDE = 1600;
/** What a stored image should come to; a photo that stays above it after every attempt is kept as it is. */
export const TARGET_BYTES = 600 * 1024;
/** Pixels a decode may take: a bound on the memory one upload can cost (a 12 MP phone photo is a third of it). */
const MAX_PIXELS = 40_000_000;
/** A hang guard for one ffmpeg or ffprobe call on a normal image; far above a real run on a loaded host. */
const HANG_GUARD_MS = 60_000;

/** JPEG attempts, best first: `-q:v` is ffmpeg's quality scale (lower is better). */
const JPEG_ATTEMPTS = [
  { side: MAX_SIDE, quality: 3 },
  { side: MAX_SIDE, quality: 6 },
  { side: MAX_SIDE, quality: 10 },
  { side: 1200, quality: 6 },
  { side: 900, quality: 6 },
  { side: 640, quality: 8 },
];
/** PNG attempts: the size of a lossless file only falls with the size of the picture. */
const PNG_ATTEMPTS = [MAX_SIDE, 1200, 900, 640].map((side) => ({ side, quality: 0 }));

/** Pixel formats that can hold transparency: the copy of such an image stays a PNG. */
const HAS_ALPHA = /^(rgba|bgra|argb|abgr|ya|yuva|gbrap|pal8)/;

interface Run {
  code: number;
  /** The hang guard killed the process: the exit code says nothing about the input. */
  killed: boolean;
  stdout: string;
  stderr: string;
}

async function run(cmd: string[], hangGuardMs: number): Promise<Run> {
  const proc = Bun.spawn(cmd, { stdout: "pipe", stderr: "pipe", stdin: "ignore" });
  let fired = false;
  const timer = setTimeout(() => {
    fired = true;
    proc.kill();
  }, hangGuardMs);
  try {
    const [stdout, stderr, code] = await Promise.all([
      new Response(proc.stdout).text(),
      new Response(proc.stderr).text(),
      proc.exited,
    ]);
    return { code, stdout, stderr, killed: fired && code !== 0 };
  } finally {
    clearTimeout(timer);
  }
}

const unreadable = () => new MemoError("bad_request", "the body is not an image that can be read");

/** The ffmpeg normaliser: decodes the first frame, scales it down, drops every tag and re-encodes it as a JPEG or, with transparency, a PNG. */
export function createFfmpegImageNormalizer({ hangGuardMs = HANG_GUARD_MS } = {}): ImageNormalizer {
  const guarded = async (cmd: string[]) => {
    const result = await run(cmd, hangGuardMs);
    // 503, not 400: the outbox sends the picture again, a 400 it gives up on.
    if (result.killed) {
      throw new MemoError("unavailable", "the image could not be converted in time, try again");
    }
    return result;
  };
  return {
    async normalize(bytes) {
      const dir = await mkdtemp(join(tmpdir(), "iris-image-"));
      try {
        const input = join(dir, "input");
        await writeFile(input, bytes);
        const probe = await guarded([
          "ffprobe",
          "-v",
          "error",
          "-select_streams",
          "v:0",
          "-show_entries",
          "stream=width,height,pix_fmt",
          "-of",
          "json",
          input,
        ]);
        if (probe.code !== 0) throw unreadable();
        const stream = (JSON.parse(probe.stdout) as { streams?: Record<string, unknown>[] })
          .streams?.[0];
        const { width, height, pix_fmt: pixFmt } = stream ?? {};
        if (typeof width !== "number" || typeof height !== "number" || width < 1 || height < 1) {
          throw unreadable();
        }
        if (width * height > MAX_PIXELS) {
          throw new MemoError(
            "bad_request",
            `the image is ${width}x${height}: send one of at most ${MAX_PIXELS / 1_000_000} megapixels`,
          );
        }
        const alpha = typeof pixFmt === "string" && HAS_ALPHA.test(pixFmt);
        const type: ImageType = alpha ? "image/png" : "image/jpeg";
        const attempts = alpha ? PNG_ATTEMPTS : JPEG_ATTEMPTS;

        let last: NormalizedImage | undefined;
        for (const [n, { side, quality }] of attempts.entries()) {
          const output = join(dir, `output-${n}.${alpha ? "png" : "jpg"}`);
          const encode = await guarded([
            "ffmpeg",
            "-v",
            "error",
            "-y",
            "-i",
            input,
            "-frames:v",
            "1",
            // Each side at most `side`, the aspect ratio kept, a smaller picture left alone.
            "-vf",
            `scale='min(${side},iw)':'min(${side},ih)':force_original_aspect_ratio=decrease`,
            // No tags (EXIF, GPS, camera), no chapters; ffmpeg applies the orientation before they go.
            "-map_metadata",
            "-1",
            "-map_chapters",
            "-1",
            "-fflags",
            "+bitexact",
            "-flags:v",
            "+bitexact",
            ...(alpha
              ? ["-c:v", "png", "-compression_level", "9"]
              : ["-c:v", "mjpeg", "-pix_fmt", "yuvj420p", "-q:v", String(quality)]),
            "-update",
            "1",
            output,
          ]);
          if (encode.code !== 0) throw unreadable();
          const encoded = new Uint8Array(await readFile(output));
          const size = imageSize(encoded, type);
          if (!size) throw unreadable();
          last = { type, bytes: encoded, ...size };
          if (encoded.byteLength <= TARGET_BYTES) break;
        }
        if (!last) throw unreadable();
        return last;
      } finally {
        await rm(dir, { recursive: true, force: true });
      }
    },
  };
}

export const ffmpegImageNormalizer = createFfmpegImageNormalizer();
