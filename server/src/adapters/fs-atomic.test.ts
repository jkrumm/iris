import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import { mkdir, mkdtemp, readdir, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { writeAtomic } from "./fs-atomic.js";

let dir: string;

beforeEach(async () => {
  dir = await mkdtemp(join(tmpdir(), "fs-atomic-"));
});

afterEach(async () => {
  await rm(dir, { recursive: true, force: true });
});

describe("writeAtomic", () => {
  it("creates the directory and writes the file", async () => {
    const file = join(dir, "nested", "a.json");
    await writeAtomic(file, "{}");
    expect(await readFile(file, "utf8")).toBe("{}");
  });

  it("removes its temp file and rethrows when the rename fails", async () => {
    // A file cannot be renamed onto a directory, so the rename after the temp write fails.
    const target = join(dir, "occupied");
    await mkdir(target);
    await expect(writeAtomic(target, "data")).rejects.toThrow();
    expect(await readdir(dir)).toEqual(["occupied"]);
  });
});
