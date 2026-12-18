import { deflateSync } from "node:zlib";

const CRC_TABLE = Array.from({ length: 256 }, (_, n) => {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});

function crc32(bytes: Uint8Array): number {
  let crc = 0xffffffff;
  for (const byte of bytes) crc = (CRC_TABLE[(crc ^ byte) & 0xff] ?? 0) ^ (crc >>> 8);
  return (crc ^ 0xffffffff) >>> 0;
}

function chunk(type: string, data: Uint8Array): Uint8Array {
  const out = new Uint8Array(12 + data.length);
  const view = new DataView(out.buffer);
  view.setUint32(0, data.length);
  out.set(new TextEncoder().encode(type), 4);
  out.set(data, 8);
  view.setUint32(8 + data.length, crc32(out.subarray(4, 8 + data.length)));
  return out;
}

export type Rgb = readonly [number, number, number];
export type Rgba = readonly [number, number, number, number];

/**
 * A PNG of `width` x `height`, each pixel from `paint(x, y)`: the demo needs a real picture without a binary in the repo. A pixel of
 * four values carries an alpha (every pixel of one picture has the same count).
 */
export function png(
  width: number,
  height: number,
  paint: (x: number, y: number) => Rgb | Rgba,
): Uint8Array {
  const channels = paint(0, 0).length;
  const raw = new Uint8Array(height * (1 + width * channels));
  for (let y = 0; y < height; y++) {
    const row = y * (1 + width * channels);
    for (let x = 0; x < width; x++) raw.set(paint(x, y), row + 1 + x * channels);
  }
  const header = new Uint8Array(13);
  const view = new DataView(header.buffer);
  view.setUint32(0, width);
  view.setUint32(4, height);
  header.set([8, channels === 4 ? 6 : 2, 0, 0, 0], 8);
  const parts = [
    new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk("IHDR", header),
    chunk("IDAT", deflateSync(raw)),
    chunk("IEND", new Uint8Array()),
  ];
  const out = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0));
  let at = 0;
  for (const part of parts) {
    out.set(part, at);
    at += part.length;
  }
  return out;
}

const PALETTE: Rgb[] = [
  [67, 116, 166],
  [44, 117, 73],
  [143, 92, 0],
  [180, 63, 61],
];

/** A build timeline: a pale ground with a faint grid and one coloured bar per row, as a report's picture might look. */
export function timelinePng(): Uint8Array {
  const width = 960;
  const height = 420;
  // The four stages of the report's table, one after the other (20 px a minute, six minutes spent waiting for a runner first).
  const bars = [
    [160, 200],
    [200, 420],
    [420, 700],
    [700, 920],
  ] as const;
  return png(width, height, (x, y) => {
    const row = Math.floor((y - 30) / 60);
    const bar = bars[row];
    const inRow = y >= 30 + row * 60 + 14 && y < 30 + row * 60 + 46;
    const color = PALETTE[0];
    if (bar && color && inRow && x >= bar[0] && x < bar[1]) return [...color, 255];
    // No background of its own: the page's card shows through in light and dark, the grid is a faint grey on either.
    if (x % 80 === 0 || y % 60 === 30) return [128, 134, 146, 70];
    return [0, 0, 0, 0];
  });
}
