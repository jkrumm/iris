import type { Database } from "bun:sqlite";
import type { Pin, PinRequest } from "../pin/pin.js";
import type { PinStore } from "../pin/store.js";
import { migrate } from "./sqlite.js";

interface PinRow {
  key: string;
  request_json: string;
  created_at: string;
  updated_at: string;
  checked_at: string;
}

const toPin = (row: PinRow): Pin => ({
  key: row.key,
  request: JSON.parse(row.request_json) as PinRequest,
  createdAt: row.created_at,
  updatedAt: row.updated_at,
  checkedAt: row.checked_at,
});

/** Pins over the same database as the memo store; the card is one JSON column, replaced as a whole. */
export function createSqlitePinStore(params: { db: Database }): PinStore {
  const { db } = params;
  migrate(db);

  return {
    get(key) {
      const row = db.query<PinRow, [string]>("SELECT * FROM pins WHERE key = ?").get(key);
      return row ? toPin(row) : null;
    },

    list() {
      return db.query<PinRow, []>("SELECT * FROM pins ORDER BY seq").all().map(toPin);
    },

    count() {
      return db.query<{ n: number }, []>("SELECT COUNT(*) AS n FROM pins").get()?.n ?? 0;
    },

    insert(pin) {
      db.query(
        "INSERT INTO pins (key, request_json, created_at, updated_at, checked_at) VALUES (?, ?, ?, ?, ?)",
      ).run(pin.key, JSON.stringify(pin.request), pin.createdAt, pin.updatedAt, pin.checkedAt);
    },

    replace({ key, request, at }) {
      db.query(
        "UPDATE pins SET request_json = ?, updated_at = ?, checked_at = ? WHERE key = ?",
      ).run(JSON.stringify(request), at, at, key);
    },

    touch({ key, at }) {
      db.query("UPDATE pins SET checked_at = ? WHERE key = ?").run(at, key);
    },

    delete(key) {
      return db.query("DELETE FROM pins WHERE key = ?").run(key).changes === 1;
    },
  };
}
