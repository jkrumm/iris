#!/usr/bin/env bun
// proof-pictures.ts: the picture check of `make proof-apple`. A run that wrote a file proved nothing yet: a window the host
// could not draw comes out as one colour, and a screen that did not change shows the one before it.
//
//   bun scripts/proof-pictures.ts <dir>...
//
// Each directory is read on its own (its *.png files, not its subdirectories). A picture of a single colour fails and is named; so does a
// group of pictures with identical bytes, since two different screens never look the same. Exit 0 when every picture passes.
import { createHash } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { inflateSync } from "node:zlib";

const SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const CHANNELS: Record<number, number> = { 0: 1, 2: 3, 3: 1, 4: 2, 6: 4 };

function paeth(left: number, up: number, upLeft: number): number {
  const estimate = left + up - upLeft;
  const toLeft = Math.abs(estimate - left);
  const toUp = Math.abs(estimate - up);
  const toUpLeft = Math.abs(estimate - upLeft);
  if (toLeft <= toUp && toLeft <= toUpLeft) return left;
  return toUp <= toUpLeft ? up : upLeft;
}

/** Whether every pixel of a PNG equals its first one. Reads 8 and 16 bit, non-interlaced files, which is what AppKit and simctl write. */
export function isSingleColor(png: Uint8Array): boolean {
  if (SIGNATURE.some((byte, index) => png[index] !== byte)) throw new Error("not a PNG");
  const view = new DataView(png.buffer, png.byteOffset, png.byteLength);
  let header:
    | { width: number; height: number; depth: number; type: number; interlace: number }
    | undefined;
  const data: Uint8Array[] = [];
  for (let at = 8; at + 8 <= png.length;) {
    const length = view.getUint32(at);
    const kind = String.fromCharCode(...png.subarray(at + 4, at + 8));
    const body = png.subarray(at + 8, at + 8 + length);
    if (kind === "IHDR") {
      header = {
        width: view.getUint32(at + 8),
        height: view.getUint32(at + 12),
        depth: body[8] ?? 0,
        type: body[9] ?? 0,
        interlace: body[12] ?? 0,
      };
    } else if (kind === "IDAT") {
      data.push(body);
    }
    at += 12 + length;
  }
  if (!header || data.length === 0) throw new Error("PNG without header or pixels");
  if (header.interlace !== 0) throw new Error("interlaced PNG is not supported");
  const channels = CHANNELS[header.type];
  if (!channels || header.width === 0 || header.height === 0)
    throw new Error("PNG of an unknown shape");
  const bitsPerPixel = channels * header.depth;
  const step = Math.max(1, bitsPerPixel >> 3);
  const stride = Math.ceil((header.width * bitsPerPixel) / 8);
  const raw = inflateSync(Buffer.concat(data));
  if (raw.length < header.height * (stride + 1)) throw new Error("PNG pixels are cut short");

  let previous = new Uint8Array(stride);
  let first: Uint8Array | undefined;
  for (let row = 0; row < header.height; row++) {
    const filter = raw[row * (stride + 1)] ?? 0;
    const line = new Uint8Array(raw.subarray(row * (stride + 1) + 1, (row + 1) * (stride + 1)));
    for (let i = 0; i < stride; i++) {
      const left = i >= step ? (line[i - step] ?? 0) : 0;
      const up = previous[i] ?? 0;
      const upLeft = i >= step ? (previous[i - step] ?? 0) : 0;
      const base =
        filter === 1
          ? left
          : filter === 2
            ? up
            : filter === 3
              ? (left + up) >> 1
              : filter === 4
                ? paeth(left, up, upLeft)
                : 0;
      line[i] = ((line[i] ?? 0) + base) & 0xff;
    }
    previous = line;
    if (bitsPerPixel < 8) {
      // Packed pixels: a one-colour picture is the same byte all over.
      first ??= line.subarray(0, 1);
      if (line.some((byte) => byte !== first?.[0])) return false;
      continue;
    }
    first ??= line.subarray(0, step);
    for (let i = 0; i < stride; i++) if (line[i] !== first[i % step]) return false;
  }
  return true;
}

/** The failures of one directory, one line each, empty when every picture passes. */
export function checkDirectory(dir: string): string[] {
  const failures: string[] = [];
  const byHash = new Map<string, string[]>();
  const names = readdirSync(dir)
    .filter((name) => name.endsWith(".png"))
    .sort();
  for (const name of names) {
    const bytes = readFileSync(join(dir, name));
    if (bytes.length === 0) {
      failures.push(`${dir}/${name}: empty file`);
      continue;
    }
    try {
      if (isSingleColor(bytes)) failures.push(`${dir}/${name}: one colour, nothing was drawn`);
    } catch (error) {
      failures.push(
        `${dir}/${name}: unreadable (${error instanceof Error ? error.message : String(error)})`,
      );
    }
    const hash = createHash("sha256").update(bytes).digest("hex");
    byHash.set(hash, [...(byHash.get(hash) ?? []), name]);
  }
  for (const [hash, group] of byHash) {
    if (group.length > 1)
      failures.push(
        `${dir}: the same picture (sha256 ${hash.slice(0, 12)}) under ${group.join(", ")}`,
      );
  }
  return failures;
}

if (import.meta.main) {
  const dirs = process.argv.slice(2);
  if (dirs.length === 0) {
    console.error("usage: bun scripts/proof-pictures.ts <dir>...");
    process.exit(2);
  }
  let failed = 0;
  for (const dir of dirs) {
    const failures = checkDirectory(dir);
    for (const failure of failures) console.log(`FAIL: ${failure}`);
    failed += failures.length;
  }
  process.exit(failed === 0 ? 0 : 1);
}
