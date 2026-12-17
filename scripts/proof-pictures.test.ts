import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { deflateSync } from "node:zlib";
import { checkDirectory, isSingleColor } from "./proof-pictures";

const CRC = (() => {
  const table = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    table[n] = c >>> 0;
  }
  return table;
})();

function crc32(bytes: Uint8Array): number {
  let c = 0xffffffff;
  for (const byte of bytes) c = (CRC[(c ^ byte) & 0xff] ?? 0) ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function chunk(kind: string, body: Uint8Array): Uint8Array {
  const out = new Uint8Array(12 + body.length);
  const view = new DataView(out.buffer);
  view.setUint32(0, body.length);
  out.set(new TextEncoder().encode(kind), 4);
  out.set(body, 8);
  view.setUint32(8 + body.length, crc32(out.subarray(4, 8 + body.length)));
  return out;
}

/** An 8 bit RGBA PNG; `filter` 0 stores the pixels as they are, 1 stores each byte as the difference to its left neighbour. */
function png(
  width: number,
  height: number,
  pixel: (x: number, y: number) => [number, number, number, number],
  filter = 0,
) {
  const rows: number[] = [];
  for (let y = 0; y < height; y++) {
    rows.push(filter);
    const line: number[] = [];
    for (let x = 0; x < width; x++) line.push(...pixel(x, y));
    for (let i = 0; i < line.length; i++)
      rows.push(
        filter === 1 ? ((line[i] ?? 0) - (i >= 4 ? (line[i - 4] ?? 0) : 0)) & 0xff : (line[i] ?? 0),
      );
  }
  const header = new Uint8Array(13);
  const view = new DataView(header.buffer);
  view.setUint32(0, width);
  view.setUint32(4, height);
  header.set([8, 6, 0, 0, 0], 8);
  const parts = [
    Uint8Array.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk("IHDR", header),
    chunk("IDAT", deflateSync(Uint8Array.from(rows))),
    chunk("IEND", new Uint8Array()),
  ];
  return Buffer.concat(parts);
}

const white = (width = 40, height = 30) => png(width, height, () => [255, 255, 255, 255]);
const stripes = (seed: number) =>
  png(40, 30, (x) => (x < 20 ? [seed, 0, 0, 255] : [255, 255, 255, 255]));

describe("isSingleColor", () => {
  it("is true for a white picture", () => {
    expect(isSingleColor(white())).toBe(true);
  });

  it("is true for one colour that is not white, stored with a Sub filter", () => {
    expect(isSingleColor(png(40, 30, () => [10, 20, 30, 255], 1))).toBe(true);
  });

  it("is false for a picture with one different pixel, in the last row", () => {
    expect(
      isSingleColor(
        png(40, 30, (x, y) => (x === 39 && y === 29 ? [254, 255, 255, 255] : [255, 255, 255, 255])),
      ),
    ).toBe(false);
  });

  it("is false for two halves, stored with a Sub filter", () => {
    expect(
      isSingleColor(png(40, 30, (x) => (x < 20 ? [0, 0, 0, 255] : [255, 255, 255, 255]), 1)),
    ).toBe(false);
  });

  it("refuses a file that is no PNG", () => {
    expect(() => isSingleColor(Buffer.from("not a picture"))).toThrow();
  });
});

describe("checkDirectory", () => {
  let dir: string;
  beforeEach(() => {
    dir = mkdtempSync(join(tmpdir(), "proof-pictures-"));
  });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));

  it("passes pictures that differ", () => {
    writeFileSync(join(dir, "window-all.png"), stripes(10));
    writeFileSync(join(dir, "window-all-dark.png"), stripes(20));
    expect(checkDirectory(dir)).toEqual([]);
  });

  it("fails a white picture and names it", () => {
    writeFileSync(join(dir, "window-all.png"), white());
    writeFileSync(join(dir, "menu.png"), stripes(10));
    const failures = checkDirectory(dir);
    expect(failures).toHaveLength(1);
    expect(failures[0]).toContain("window-all.png");
    expect(failures[0]).toContain("one colour");
  });

  it("fails pictures with identical bytes and names every one of them", () => {
    writeFileSync(join(dir, "menu.png"), stripes(10));
    writeFileSync(join(dir, "menu-dark.png"), stripes(10));
    writeFileSync(join(dir, "other.png"), stripes(30));
    const failures = checkDirectory(dir);
    expect(failures).toHaveLength(1);
    expect(failures[0]).toContain("menu-dark.png, menu.png");
  });

  it("reads a directory on its own, not the ones below it", () => {
    mkdirSync(join(dir, "tour"));
    writeFileSync(join(dir, "tour", "white.png"), white());
    writeFileSync(join(dir, "launch.png"), stripes(10));
    expect(checkDirectory(dir)).toEqual([]);
  });

  it("names a file that is not a PNG", () => {
    writeFileSync(join(dir, "broken.png"), "nope");
    expect(checkDirectory(dir)[0]).toContain("broken.png: unreadable");
  });
});
