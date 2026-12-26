import { readdir, rm, stat } from "node:fs/promises";
import { join } from "node:path";
import type { AudioStore } from "../ports/audio.js";
import { writeAtomic } from "./fs-atomic.js";

const SAFE_ID = /^[0-9a-f-]{8,64}$/i;

/** Segments live at `<root>/<id>/<index, 6 digits>.m4a`, the combined recording at `<root>/<id>/combined.m4a`. */
export function createFsAudioStore(root: string): AudioStore {
  const dirOf = (id: string) => {
    if (!SAFE_ID.test(id)) throw new Error(`unsafe memo id: ${id}`);
    return join(root, id);
  };
  const pathOf = ({ id, index }: { id: string; index: number }) => {
    if (!Number.isInteger(index) || index < 0 || index > 999_999) {
      throw new Error(`segment index out of range: ${index}`);
    }
    return join(dirOf(id), `${String(index).padStart(6, "0")}.m4a`);
  };

  const combinedOf = (id: string) => join(dirOf(id), "combined.m4a");
  /** The names in `dir`, none when it does not exist; any other failure is not "no audio" and rejects. */
  const namesIn = (dir: string) =>
    readdir(dir).catch((err: NodeJS.ErrnoException) => {
      if (err.code === "ENOENT") return [] as string[];
      throw err;
    });

  return {
    async put({ id, index, bytes }) {
      await writeAtomic(pathOf({ id, index }), bytes);
    },
    path: pathOf,
    async removeSegment(params) {
      await rm(pathOf(params), { force: true });
    },
    async readCombined(id) {
      const file = Bun.file(combinedOf(id));
      return (await file.exists()) ? file : null;
    },
    async putCombined({ id, bytes }) {
      await writeAtomic(combinedOf(id), bytes);
    },
    async remove(id) {
      const dir = dirOf(id);
      const sizes = await Promise.all(
        (await namesIn(dir)).map((name) =>
          stat(join(dir, name)).then(
            (s) => s.size,
            () => 0,
          ),
        ),
      );
      await rm(dir, { recursive: true, force: true });
      return sizes.reduce((sum, size) => sum + size, 0);
    },
    async has(id) {
      return (await namesIn(dirOf(id))).length > 0;
    },
    async ids() {
      return (await namesIn(root)).filter((name) => SAFE_ID.test(name));
    },
  };
}
