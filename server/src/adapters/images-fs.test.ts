import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import { mkdtemp, readdir, rm, utimes, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createFsImageStore } from "./images-fs.js";

const A = "a".repeat(32);
const B = "b".repeat(32);
let dir: string;

beforeEach(async () => {
  dir = await mkdtemp(join(tmpdir(), "iris-images-"));
});
afterEach(() => rm(dir, { recursive: true, force: true }));

describe("fs ImageStore", () => {
  it("reads back what it wrote under <dir>/<id>.<ext>, and misses for an unknown or unsafe id", async () => {
    const store = createFsImageStore(join(dir, "images"));
    expect(await store.get(A)).toBeNull();
    await store.put({ id: A, type: "image/jpeg", bytes: new Uint8Array([1, 2]) });
    await store.put({ id: B, type: "image/png", bytes: new Uint8Array([3]) });
    expect(await store.get(A)).toEqual({ type: "image/jpeg", bytes: new Uint8Array([1, 2]) });
    expect(await store.get(B)).toEqual({ type: "image/png", bytes: new Uint8Array([3]) });
    expect((await readdir(join(dir, "images"))).toSorted()).toEqual([`${A}.jpg`, `${B}.png`]);
    expect(await store.get("../../etc/passwd")).toBeNull();
    await expect(
      store.put({ id: "../x", type: "image/png", bytes: new Uint8Array() }),
    ).rejects.toThrow("unsafe");
  });

  it("lists the images with their age and mark, and ignores other files", async () => {
    const store = createFsImageStore(dir);
    expect(await createFsImageStore(join(dir, "none")).list()).toEqual([]);
    await store.put({ id: A, type: "image/jpeg", bytes: new Uint8Array([1]) });
    await store.put({ id: B, type: "image/png", bytes: new Uint8Array([1]) });
    await store.markReferenced(B);
    await writeFile(join(dir, "notes.txt"), "x");
    await writeFile(join(dir, `${A}.jpg.tmp`), "x");
    const old = new Date("2026-01-01T00:00:00Z");
    await utimes(join(dir, `${A}.jpg`), old, old);
    const listed = (await store.list()).toSorted((x, y) => x.id.localeCompare(y.id));
    expect(listed).toEqual([
      { id: A, storedAt: old.getTime(), referenced: false },
      { id: B, storedAt: expect.any(Number), referenced: true },
    ]);
  });

  it("touch moves the age to now and clears the mark; it is false for an unknown image", async () => {
    const store = createFsImageStore(dir);
    expect(await store.touch(A)).toBe(false);
    await store.put({ id: A, type: "image/jpeg", bytes: new Uint8Array([1]) });
    await store.markReferenced(A);
    const old = new Date("2026-01-01T00:00:00Z");
    await utimes(join(dir, `${A}.jpg`), old, old);
    expect(await store.touch(A)).toBe(true);
    const [entry] = await store.list();
    expect(entry?.referenced).toBe(false);
    expect(Date.now() - (entry?.storedAt ?? 0)).toBeLessThan(10_000);
  });

  it("removes the file and its mark, and a mark for no image is not made", async () => {
    const store = createFsImageStore(dir);
    await store.markReferenced(A);
    expect(await readdir(dir)).toEqual([]);
    await store.put({ id: A, type: "image/png", bytes: new Uint8Array([1]) });
    await store.markReferenced(A);
    await store.remove(A);
    await store.remove(B);
    expect(await readdir(dir)).toEqual([]);
  });
});
