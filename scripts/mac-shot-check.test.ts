import { expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { crc32, deflateSync } from "node:zlib";
import { checkShots } from "./mac-shot-check";

/** A 2 x 1 RGB PNG of the two pixels given. */
function png(left: number, right: number): Uint8Array {
  const chunk = (kind: string, body: Buffer) => {
    const head = Buffer.alloc(4);
    head.writeUInt32BE(body.length);
    const typed = Buffer.concat([Buffer.from(kind), body]);
    const tail = Buffer.alloc(4);
    tail.writeUInt32BE(crc32(typed));
    return Buffer.concat([head, typed, tail]);
  };
  const header = Buffer.from([0, 0, 0, 2, 0, 0, 0, 1, 8, 2, 0, 0, 0]);
  const row = Buffer.from([0, left, left, left, right, right, right]);
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk("IHDR", header),
    chunk("IDAT", deflateSync(row)),
    chunk("IEND", Buffer.alloc(0)),
  ]);
}

test("a run passes with every picture drawn and fails on a blank, an absent or a missed one", () => {
  const folder = mkdtempSync(join(tmpdir(), "shots-"));
  const manifest = (files: string[], missing: string[] = []) =>
    writeFileSync(
      join(folder, "manifest.json"),
      JSON.stringify({ pictures: files.map((file) => ({ file })), missing }),
    );
  writeFileSync(join(folder, "main-chats.png"), png(0, 255));
  writeFileSync(join(folder, "blank.png"), png(7, 7));

  manifest(["main-chats.png"]);
  expect(checkShots(folder, ["main-chats"])).toEqual([]);

  manifest(["blank.png", "gone.png"], ["viewer: no window opened for the pin"]);
  expect(checkShots(folder, ["main-chats"])).toEqual([
    "missing: viewer: no window opened for the pin",
    "main-chats.png: not in the manifest",
    "blank.png: one colour, nothing was drawn",
    "gone.png: named in the manifest, not written",
  ]);
  manifest(["main-chats.png", "open-1.png"]);
  writeFileSync(join(folder, "open-1.png"), png(1, 2));
  expect(checkShots(folder, ["main-chats"])).toEqual([
    "open-1.png: a window opened by itself (undefined)",
  ]);
  rmSync(folder, { recursive: true, force: true });
});
