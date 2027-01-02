import type { Database } from "bun:sqlite";
import type { PresetStore } from "../memo/presets.js";
import type { Clock } from "../ports/clock.js";
import { migrate } from "./sqlite.js";

/** The replaced preset list, one row, over the same database as the memo store. */
export function createSqlitePresetStore({
  db,
  clock,
}: {
  db: Database;
  clock: Clock;
}): PresetStore {
  migrate(db);
  return {
    load: () =>
      db.query<{ list_json: string }, []>("SELECT list_json FROM preset_list").get()?.list_json ??
      null,
    save(list) {
      db.query(
        `INSERT INTO preset_list (id, list_json, updated_at) VALUES (1, ?, ?)
         ON CONFLICT (id) DO UPDATE SET list_json = excluded.list_json, updated_at = excluded.updated_at`,
      ).run(list, clock.now().toISOString());
    },
    clear() {
      db.query("DELETE FROM preset_list").run();
    },
  };
}
