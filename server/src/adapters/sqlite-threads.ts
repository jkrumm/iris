import type { Database } from "bun:sqlite";
import { MemoError } from "../memo/errors.js";
import {
  threadTitle,
  type Conversation,
  type Memo,
  type Thread,
  type ThreadKind,
} from "../memo/memo.js";
import type { ThreadStore } from "../memo/store.js";

interface ThreadRow {
  id: string;
  kind: string;
  title: string;
  preset: string | null;
  preset_run: string | null;
  created_at: string;
  updated_at: string;
  last_memo_id: string | null;
  unread: number;
}

/**
 * A thread's columns with `last_memo_id` moved off a soft-deleted memo: it becomes the thread's newest live memo
 * (null when none is left).
 */
const THREAD_SELECT = `threads.id, threads.kind, threads.title, threads.preset, threads.preset_run, threads.created_at, threads.updated_at,
  CASE WHEN EXISTS (SELECT 1 FROM memos m WHERE m.id = threads.last_memo_id AND m.deleted_at IS NOT NULL)
    THEN (SELECT m.id FROM memos m WHERE m.thread_id = threads.id AND m.deleted_at IS NULL ORDER BY m.seq DESC LIMIT 1)
    ELSE threads.last_memo_id
  END AS last_memo_id,
  (SELECT count(*) FROM posts p JOIN memos m ON m.id = p.memo_id
    WHERE m.thread_id = threads.id AND m.deleted_at IS NULL AND m.seq > threads.read_seq) AS unread`;

/** A thread whose memos are all soft-deleted is hidden from the list until one is restored. */
const NOT_ALL_DELETED = `(EXISTS (SELECT 1 FROM memos m WHERE m.thread_id = threads.id AND m.deleted_at IS NULL)
  OR NOT EXISTS (SELECT 1 FROM memos m WHERE m.thread_id = threads.id))`;

interface ConversationRow {
  thread_id: string;
  turns: number;
  favorite: number;
  posts: number;
  unread: number;
  first_id: string;
  summary_json: string | null;
  transcript: string | null;
  title: string | null;
}

/** The first turn's headline, else the thread's title, else the start of the first transcript. A posted conversation keeps its own title. */
function conversationTitle(row: ConversationRow): string {
  if (row.posts === 0 && row.summary_json !== null) {
    try {
      const headline: unknown = (JSON.parse(row.summary_json) as { headline?: unknown }).headline;
      if (typeof headline === "string" && headline.trim() !== "") return headline;
    } catch {
      // an unreadable summary is no title; the fallbacks below apply
    }
  }
  if (row.title !== null && row.title.trim() !== "") return row.title;
  return row.transcript === null ? "" : threadTitle(row.transcript);
}

const toThread = (row: ThreadRow): Thread => ({
  id: row.id,
  kind: row.kind as ThreadKind,
  title: row.title,
  preset: row.preset,
  presetRun: row.preset_run,
  createdAt: row.created_at,
  updatedAt: row.updated_at,
  lastMemoId: row.last_memo_id,
  unread: row.unread,
});

const encodeCursor = (row: ThreadRow) =>
  Buffer.from(JSON.stringify([row.updated_at, row.id])).toString("base64url");

function decodeCursor(cursor: string): { updatedAt: string; id: string } {
  try {
    const parsed: unknown = JSON.parse(Buffer.from(cursor, "base64url").toString());
    if (
      Array.isArray(parsed) &&
      parsed.length === 2 &&
      typeof parsed[0] === "string" &&
      typeof parsed[1] === "string"
    ) {
      return { updatedAt: parsed[0], id: parsed[1] };
    }
  } catch {
    // fall through to the error below
  }
  throw new MemoError("bad_request", "invalid cursor");
}

/**
 * The thread read model over the memo database. The rows are written by the memo store: `openThread` as a memo's
 * first turn starts, and `completeStep` (`act` upserts the thread it ran in); `memosOfThread` is the memo store's, so a thread's memos serialize like any other.
 */
export function createSqliteThreadStore(params: {
  db: Database;
  /** One query for the live memos of a thread, oldest first, serialized like any other memo. */
  memosOfThread: (threadId: string) => Memo[];
}): ThreadStore {
  const { db, memosOfThread } = params;
  return {
    getThread(id) {
      const row = db
        .query<ThreadRow, [string]>(`SELECT ${THREAD_SELECT} FROM threads WHERE id = ?`)
        .get(id);
      return row ? toThread(row) : null;
    },

    listThreads({ limit, cursor }) {
      const after = cursor == null ? null : decodeCursor(cursor);
      const rows = db
        .query<ThreadRow, (string | number | null)[]>(
          `SELECT ${THREAD_SELECT} FROM threads
           WHERE ${NOT_ALL_DELETED}
             AND (? IS NULL OR updated_at < ? OR (updated_at = ? AND id < ?))
           ORDER BY updated_at DESC, id DESC LIMIT ?`,
        )
        .all(
          after?.updatedAt ?? null,
          after?.updatedAt ?? null,
          after?.updatedAt ?? null,
          after?.id ?? null,
          limit + 1,
        );
      const page = rows.slice(0, limit);
      const last = page.at(-1);
      return {
        threads: page.map(toThread),
        nextCursor: rows.length > limit && last ? encodeCursor(last) : null,
      };
    },

    listThreadMemos: memosOfThread,

    conversations(threadIds) {
      const found = new Map<string, Conversation>();
      if (threadIds.length === 0) return found;
      const marks = threadIds.map(() => "?").join(", ");
      const rows = db
        .query<ConversationRow, string[]>(
          `SELECT g.thread_id, g.turns, g.favorite, g.posts, first.id AS first_id, first.summary_json, first.transcript, t.title,
             (SELECT count(*) FROM posts p JOIN memos m ON m.id = p.memo_id
               WHERE m.thread_id = g.thread_id AND m.deleted_at IS NULL AND m.seq > t.read_seq) AS unread
           FROM (SELECT thread_id, count(*) AS turns, max(favorite) AS favorite, min(seq) AS first_seq, count(posts.memo_id) AS posts
                 FROM memos LEFT JOIN posts ON posts.memo_id = memos.id
                 WHERE thread_id IN (${marks}) AND deleted_at IS NULL GROUP BY thread_id HAVING count(*) >= 2 OR count(posts.memo_id) > 0) g
           JOIN memos first ON first.seq = g.first_seq
           LEFT JOIN threads t ON t.id = g.thread_id`,
        )
        .all(...threadIds);
      for (const row of rows) {
        found.set(row.thread_id, {
          id: row.first_id,
          title: conversationTitle(row),
          turns: row.turns,
          favorite: row.favorite === 1,
          unread: row.unread,
        });
      }
      return found;
    },

    listToldChats(id) {
      const rows = db
        .query<{ id: string }, [string]>(
          "SELECT id FROM memos WHERE thread_id = ? AND chat_told_at IS NOT NULL",
        )
        .all(id);
      return new Set(rows.map((row) => row.id));
    },

    listThreadReplies(id) {
      const rows = db
        .query<{ memo_id: string; finished_at: string }, [string]>(
          `SELECT s.memo_id, s.finished_at FROM memo_steps s JOIN memos m ON m.id = s.memo_id
           WHERE m.thread_id = ? AND m.deleted_at IS NULL AND s.step = 'act' AND s.status = 'done'
             AND s.finished_at IS NOT NULL`,
        )
        .all(id);
      return new Map(rows.map((row) => [row.memo_id, row.finished_at]));
    },
  };
}
