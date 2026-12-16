import { readdir, readFile, rm, stat, utimes, writeFile } from "node:fs/promises";
import { join } from "node:path";
import type { ImageStore, ImageType } from "../ports/images.js";
import { writeAtomic } from "./fs-atomic.js";

const ID = /^[0-9a-f]{32}$/;
const EXTENSIONS: Record<ImageType, string> = { "image/jpeg": "jpg", "image/png": "png" };
const TYPES: Record<string, ImageType> = { jpg: "image/jpeg", png: "image/png" };

const missing = (err: unknown) => (err as NodeJS.ErrnoException | undefined)?.code === "ENOENT";

/**
 * Images live at `<dir>/<id>.jpg|png`; the age is the file's mtime. A `<id>.ref` file next to it is the mark that a sweep saw
 * a document refer to the image. The id is checked before it becomes a path.
 */
export function createFsImageStore(dir: string): ImageStore {
  const fileOf = (id: string, type: ImageType) => join(dir, `${id}.${EXTENSIONS[type]}`);
  const markOf = (id: string) => join(dir, `${id}.ref`);

  async function find(id: string) {
    if (!ID.test(id)) return null;
    for (const type of ["image/jpeg", "image/png"] as const) {
      try {
        return { type, file: fileOf(id, type), mtimeMs: (await stat(fileOf(id, type))).mtimeMs };
      } catch (err) {
        if (!missing(err)) throw err;
      }
    }
    return null;
  }

  return {
    async put({ id, type, bytes }) {
      if (!ID.test(id)) throw new Error(`unsafe image id: ${id}`);
      await writeAtomic(fileOf(id, type), bytes);
    },
    async get(id) {
      const found = await find(id);
      if (!found) return null;
      try {
        return { type: found.type, bytes: new Uint8Array(await readFile(found.file)) };
      } catch (err) {
        if (missing(err)) return null;
        throw err;
      }
    },
    async touch(id) {
      const found = await find(id);
      if (!found) return false;
      const now = new Date();
      try {
        await utimes(found.file, now, now);
      } catch (err) {
        if (missing(err)) return false;
        throw err;
      }
      await rm(markOf(id), { force: true });
      return true;
    },
    async markReferenced(id) {
      if (!ID.test(id)) return;
      if (await find(id)) await writeFile(markOf(id), "");
    },
    async list() {
      let names: string[];
      try {
        names = await readdir(dir);
      } catch (err) {
        if (missing(err)) return [];
        throw err;
      }
      const marked = new Set(names.filter((n) => n.endsWith(".ref")).map((n) => n.slice(0, -4)));
      const out: { id: string; storedAt: number; referenced: boolean }[] = [];
      for (const name of names) {
        const [id = "", ext = ""] = name.split(".");
        if (!ID.test(id) || !(ext in TYPES) || name.split(".").length !== 2) continue;
        try {
          out.push({
            id,
            storedAt: (await stat(join(dir, name))).mtimeMs,
            referenced: marked.has(id),
          });
        } catch (err) {
          if (!missing(err)) throw err;
        }
      }
      return out;
    },
    async remove(id) {
      if (!ID.test(id)) return;
      await Promise.all([
        rm(fileOf(id, "image/jpeg"), { force: true }),
        rm(fileOf(id, "image/png"), { force: true }),
        rm(markOf(id), { force: true }),
      ]);
    },
  };
}
