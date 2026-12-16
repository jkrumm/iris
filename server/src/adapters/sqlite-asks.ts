import type { Database } from "bun:sqlite";
import type { Ask, AskAnswer, AskOutcome, AskRequest, AskState } from "../ask/ask.js";
import type { AskStore } from "../ask/store.js";
import { migrate } from "./sqlite.js";

interface AskRow {
  id: string;
  caller: string;
  key: string;
  request_json: string;
  state: string;
  due_at: string | null;
  created_at: string;
  closed_at: string | null;
  answer_json: string | null;
  outcome_json: string | null;
}

const toAsk = (row: AskRow): Ask => ({
  id: row.id,
  caller: row.caller,
  key: row.key,
  request: JSON.parse(row.request_json) as AskRequest,
  dueAt: row.due_at,
  state: row.state as AskState,
  createdAt: row.created_at,
  closedAt: row.closed_at,
  answer: row.answer_json === null ? null : (JSON.parse(row.answer_json) as AskAnswer),
  outcome: row.outcome_json === null ? null : (JSON.parse(row.outcome_json) as AskOutcome),
});

// Open asks first, the soonest due first and those with no time after them; then every other ask, oldest first.
const ORDER = `ORDER BY state <> 'open', (state = 'open' AND due_at IS NULL), CASE WHEN state = 'open' THEN due_at END,
  created_at, rowid`;

/** Asks over the same database as the memo store; the question is one JSON column, as it never changes. */
export function createSqliteAskStore(params: { db: Database }): AskStore {
  const { db } = params;
  migrate(db);

  const byId = (id: string) =>
    db.query<AskRow, [string]>("SELECT * FROM asks WHERE id = ?").get(id);

  return {
    insert(ask) {
      db.query(
        `INSERT INTO asks (id, caller, key, request_json, state, due_at, created_at, closed_at, answer_json, outcome_json)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      ).run(
        ask.id,
        ask.caller,
        ask.key,
        JSON.stringify(ask.request),
        ask.state,
        ask.dueAt,
        ask.createdAt,
        ask.closedAt,
        ask.answer === null ? null : JSON.stringify(ask.answer),
        ask.outcome === null ? null : JSON.stringify(ask.outcome),
      );
    },

    get(id) {
      const row = byId(id);
      return row ? toAsk(row) : null;
    },

    findByKey({ caller, key }) {
      const row = db
        .query<AskRow, [string, string]>("SELECT * FROM asks WHERE caller = ? AND key = ?")
        .get(caller, key);
      return row ? toAsk(row) : null;
    },

    list({ state }) {
      const rows =
        state === undefined
          ? db.query<AskRow, []>(`SELECT * FROM asks ${ORDER}`).all()
          : db.query<AskRow, [string]>(`SELECT * FROM asks WHERE state = ? ${ORDER}`).all(state);
      return rows.map(toAsk);
    },

    close({ id, state, at, answer }) {
      const { changes } = db
        .query(
          "UPDATE asks SET state = ?, closed_at = ?, answer_json = ? WHERE id = ? AND state = 'open'",
        )
        .run(state, at, answer === undefined ? null : JSON.stringify(answer), id);
      return changes === 1;
    },

    setOutcome({ id, outcome }) {
      const { changes } = db
        .query("UPDATE asks SET outcome_json = ? WHERE id = ? AND state <> 'open'")
        .run(JSON.stringify(outcome), id);
      return changes === 1;
    },

    listDue(at) {
      return db
        .query<{ id: string }, [string]>(
          "SELECT id FROM asks WHERE state = 'open' AND due_at IS NOT NULL AND due_at <= ? ORDER BY due_at",
        )
        .all(at)
        .map((row) => row.id);
    },

    purgeClosedBefore(at) {
      return db.query("DELETE FROM asks WHERE closed_at IS NOT NULL AND closed_at < ?").run(at)
        .changes;
    },
  };
}
