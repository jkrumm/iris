import type { Database } from "bun:sqlite";
import type { CallLanguage, CallReason } from "../call/call.js";
import type { CallMessage, CallRecord, CallStore } from "../call/store.js";
import type { TurnCost } from "../call/cost.js";
import type { CallTiming } from "../call/timing.js";
import type { ThreadMessage } from "../memo/memo.js";
import { inheritFavorite } from "./sqlite.js";

interface CallRow {
  memo_id: string;
  thread_id: string;
  device: string;
  language: string;
  state: string;
  reason: string | null;
  seconds: number | null;
  door_session: string | null;
  started_at: string;
  ended_at: string | null;
}

const CALL_SELECT = `SELECT c.memo_id, m.thread_id, c.device, c.language, c.state, c.reason, c.seconds, c.door_session,
  c.started_at, c.ended_at FROM calls c JOIN memos m ON m.id = c.memo_id`;

const toRecord = (row: CallRow): CallRecord => ({
  id: row.memo_id,
  conversationId: row.thread_id,
  device: row.device,
  language: row.language as CallLanguage,
  state: row.state === "live" ? "live" : "ended",
  startedAt: row.started_at,
  endedAt: row.ended_at,
  seconds: row.seconds,
  reason: row.reason as CallReason | null,
});

/** Calls over the memo database, whose store has migrated it. A call is a memo row (its entry in the conversation) plus these rows. */
export function createSqliteCallStore({ db }: { db: Database }): CallStore {
  const get = (id: string) => {
    const row = db.query<CallRow, [string]>(`${CALL_SELECT} WHERE c.memo_id = ?`).get(id);
    return row ? toRecord(row) : null;
  };

  const begin = db.transaction((params: Parameters<CallStore["begin"]>[0]): CallRecord => {
    const { id, device, language, threadId, title, headline, sessionId, warmUp, at } = params;
    const thread = threadId ?? id;
    // The thread row first: the search index reads its title when the memo lands.
    if (threadId === null) {
      db.query(
        `INSERT INTO threads (id, kind, title, created_at, updated_at, last_memo_id) VALUES (?, 'hermes', ?, ?, ?, ?)`,
      ).run(thread, title, at, at, id);
    } else {
      db.query("UPDATE threads SET updated_at = ?, last_memo_id = ? WHERE id = ?").run(
        at,
        id,
        thread,
      );
    }
    db.query(
      `INSERT INTO memos (id, mode, device, started_at, state, kind, summary_json, thread_id, created_at, updated_at)
       VALUES (?, 'hermes', ?, ?, 'notified', 'call', ?, ?, ?, ?)`,
    ).run(id, device, at, JSON.stringify({ headline, detail: "", spoken: "" }), thread, at, at);
    inheritFavorite(db, { id, threadId: threadId ?? undefined });
    db.query(
      `INSERT INTO calls (memo_id, device, language, state, door_session, warm_up, started_at)
       VALUES (?, ?, ?, 'live', ?, ?, ?)`,
    ).run(id, device, language, sessionId, warmUp ? "pending" : null, at);
    const record = get(id);
    if (!record) throw new Error("the call row was not stored");
    return record;
  });

  const end = db.transaction((params: Parameters<CallStore["end"]>[0]): CallRecord | null => {
    const { id, at, reason, seconds, costUsd, headline, timing } = params;
    const result = db
      .query(
        `UPDATE calls SET state = 'ended', reason = ?, seconds = ?, cost_usd = ?, ended_at = ?, timing_json = ?, title_pending = 1
         WHERE memo_id = ? AND state = 'live'`,
      )
      .run(reason, seconds, costUsd, at, timing && JSON.stringify(timing), id);
    if (result.changes === 0) return null;
    // `audio_seconds` is the length the rows show; a call has no recording behind it.
    db.query(
      "UPDATE memos SET summary_json = ?, audio_seconds = ?, updated_at = ? WHERE id = ?",
    ).run(JSON.stringify({ headline, detail: "", spoken: "" }), seconds, at, id);
    db.query(
      "UPDATE threads SET updated_at = ? WHERE id = (SELECT thread_id FROM memos WHERE id = ?)",
    ).run(at, id);
    return get(id);
  });

  const titleDone = (id: string) => {
    db.query("UPDATE calls SET title_pending = 0 WHERE memo_id = ?").run(id);
  };

  const setTitle = db.transaction((params: Parameters<CallStore["setTitle"]>[0]): string[] => {
    const { id, headline, at } = params;
    titleDone(id);
    db.query("UPDATE memos SET summary_json = ?, updated_at = ? WHERE id = ?").run(
      JSON.stringify({ headline, detail: "", spoken: "" }),
      at,
      id,
    );
    // A conversation the call began has the call's id; one it only joined keeps its title. Its place in the list stays.
    db.query("UPDATE threads SET title = ? WHERE id = ?").run(headline, id);
    return db
      .query<{ id: string }, [string, string]>(
        `SELECT id FROM memos WHERE deleted_at IS NULL AND (id = ? OR id = (SELECT m.id FROM memos m
           WHERE m.thread_id = (SELECT thread_id FROM memos WHERE id = ?) AND m.deleted_at IS NULL
           ORDER BY m.seq DESC LIMIT 1))`,
      )
      .all(id, id)
      .map((row) => row.id);
  });

  return {
    begin,
    get,
    end,
    setTitle,
    titleDone,

    titlePending() {
      return db
        .query<{ memo_id: string }, []>(
          "SELECT memo_id FROM calls WHERE title_pending = 1 AND state = 'ended' ORDER BY started_at",
        )
        .all()
        .map((row) => row.memo_id);
    },

    timing(callId) {
      const row = db
        .query<{ timing_json: string | null }, [string]>(
          "SELECT timing_json FROM calls WHERE memo_id = ?",
        )
        .get(callId);
      return row?.timing_json ? (JSON.parse(row.timing_json) as CallTiming) : null;
    },

    listLive() {
      return db
        .query<CallRow, []>(`${CALL_SELECT} WHERE c.state = 'live' ORDER BY c.started_at`)
        .all()
        .map((row) => ({ record: toRecord(row), sessionId: row.door_session }));
    },

    addMessage({ callId, role, content, at }) {
      db.query(
        `INSERT INTO call_messages (call_id, seq, role, content, created_at)
         VALUES (?, COALESCE((SELECT max(seq) FROM call_messages WHERE call_id = ?), 0) + 1, ?, ?, ?)`,
      ).run(callId, callId, role, content, at);
    },

    messages(callId) {
      return db
        .query<{ role: "owner" | "voice"; content: string; created_at: string }, [string]>(
          "SELECT role, content, created_at FROM call_messages WHERE call_id = ? ORDER BY seq",
        )
        .all(callId)
        .map((row): CallMessage => ({
          role: row.role,
          content: row.content,
          createdAt: row.created_at,
        }));
    },

    threadMessages(threadId) {
      return db
        .query<
          { call_id: string; role: "owner" | "voice"; content: string; created_at: string },
          [string]
        >(
          `SELECT cm.call_id, cm.role, cm.content, cm.created_at FROM call_messages cm
           JOIN memos m ON m.id = cm.call_id
           WHERE m.thread_id = ? AND m.deleted_at IS NULL ORDER BY cm.created_at, cm.call_id, cm.seq`,
        )
        .all(threadId)
        .map((row): ThreadMessage => ({
          memoId: row.call_id,
          role: row.role === "owner" ? "user" : "assistant",
          content: row.content,
          createdAt: row.created_at,
        }));
    },

    costs(callId) {
      const call = db
        .query<
          {
            cost_usd: number | null;
            warm_up: string | null;
            warm_up_cost_usd: number | null;
            ended_at: string | null;
          },
          [string]
        >("SELECT cost_usd, warm_up, warm_up_cost_usd, ended_at FROM calls WHERE memo_id = ?")
        .get(callId);
      // LEFT JOIN on the memo: a task whose memo is gone stays counted, with no state, so the total says it is incomplete.
      const rows = db
        .query<
          {
            memo_id: string;
            memo_state: string | null;
            retried_cost_usd: number;
            retried_unknown: number;
            step: string | null;
            status: string | null;
            cost_usd: number | null;
            finished_at: string | null;
          },
          [string]
        >(
          `SELECT t.memo_id, t.retried_cost_usd, t.retried_unknown, m.state AS memo_state, s.step, s.status, s.cost_usd, s.finished_at
           FROM call_tasks t
           LEFT JOIN memos m ON m.id = t.memo_id
           LEFT JOIN memo_steps s ON s.memo_id = t.memo_id AND s.step IN ('act', 'summarize')
           WHERE t.call_id = ? ORDER BY t.created_at, t.memo_id`,
        )
        .all(callId);
      const turns: TurnCost[] = [];
      for (const row of rows) {
        let turn = turns[turns.length - 1];
        if (turn?.memoId !== row.memo_id) {
          turn = {
            memoId: row.memo_id,
            memoState: row.memo_state ?? "",
            steps: [],
            retried: { usd: row.retried_cost_usd, unknown: row.retried_unknown === 1 },
          };
          turns.push(turn);
        }
        if (row.step !== null && row.status !== null) {
          turn.steps.push({
            step: row.step,
            status: row.status,
            costUsd: row.cost_usd,
            finishedAt: row.finished_at,
          });
        }
      }
      return {
        endedAt: call?.ended_at ?? null,
        voiceUsd: call?.cost_usd ?? null,
        warmUp: call?.warm_up
          ? { done: call.warm_up === "done", costUsd: call.warm_up_cost_usd }
          : null,
        turns,
      };
    },

    settleWarmUp(callId, costUsd) {
      db.query("UPDATE calls SET warm_up = 'done', warm_up_cost_usd = ? WHERE memo_id = ?").run(
        costUsd,
        callId,
      );
    },

    addTask({ memoId, callId, preface, at }) {
      db.query(
        "INSERT OR REPLACE INTO call_tasks (memo_id, call_id, preface, created_at) VALUES (?, ?, ?, ?)",
      ).run(memoId, callId, preface, at);
    },

    taskOf(memoId) {
      const row = db
        .query<{ call_id: string; preface: string | null }, [string]>(
          "SELECT call_id, preface FROM call_tasks WHERE memo_id = ?",
        )
        .get(memoId);
      return row ? { callId: row.call_id, preface: row.preface } : null;
    },
  };
}
