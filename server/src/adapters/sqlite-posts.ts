import type { Database } from "bun:sqlite";
import { rateLimited } from "../post/post.js";
import type { PostRef, PostStore } from "../post/store.js";
import type { Clock } from "../ports/clock.js";
import {
  inheritFavorite,
  inheritTopic,
  insertReplyArtifacts,
  insertReplyAssets,
} from "./sqlite.js";

interface KeyRow {
  memo_id: string;
  thread_id: string;
  created_at: string;
  hash: string;
}

/** Posts over the memo database, whose store has migrated it. */
export function createSqlitePostStore({ db, clock }: { db: Database; clock: Clock }): PostStore {
  const findByKey = ({ caller, key }: { caller: string; key: string }) => {
    const row = db
      .query<KeyRow, [string, string]>(
        `SELECT p.memo_id, m.thread_id, p.created_at, p.hash FROM posts p JOIN memos m ON m.id = p.memo_id
         WHERE p.caller = ? AND p.key = ?`,
      )
      .get(caller, key);
    if (!row) return null;
    const post: PostRef = {
      id: row.memo_id,
      conversationId: row.thread_id,
      createdAt: row.created_at,
    };
    return { post, hash: row.hash };
  };

  const countSince = ({ caller, since }: { caller: string; since: string }) =>
    db
      .query<{ n: number }, [string, string]>(
        "SELECT count(*) AS n FROM posts WHERE caller = ? AND created_at >= ?",
      )
      .get(caller, since)?.n ?? 0;

  const create = db.transaction((params: Parameters<PostStore["create"]>[0]) => {
    const { id, caller, key, hash, from, quiet, conversation, body, headline, sentence, staged } =
      params;
    const existing = key === null ? null : findByKey({ caller, key });
    if (existing) return { ...existing, created: false };
    if (countSince({ caller, since: params.limit.since }) >= params.limit.max) throw rateLimited();
    const at = clock.now().toISOString();
    const standing =
      conversation === null
        ? null
        : db
            .query<{ id: string }, [string, string]>(
              "SELECT id FROM threads WHERE sender = ? AND conversation = ?",
            )
            .get(caller, conversation);
    const threadId = standing?.id ?? id;
    // The thread row first: the search index reads its title when the memo lands.
    if (standing) {
      db.query("UPDATE threads SET updated_at = ?, last_memo_id = ? WHERE id = ?").run(
        at,
        id,
        threadId,
      );
    } else {
      db.query(
        `INSERT INTO threads (id, kind, title, created_at, updated_at, last_memo_id, sender, conversation)
         VALUES (?, 'hermes', ?, ?, ?, ?, ?, ?)`,
      ).run(threadId, headline, at, at, id, caller, conversation);
    }
    db.query(
      `INSERT INTO memos (id, mode, device, started_at, state, reply_text, summary_json, thread_id, reply_assets_failed,
         created_at, updated_at)
       VALUES (?, 'hermes', ?, ?, 'notified', ?, ?, ?, ?, ?, ?)`,
    ).run(
      id,
      caller,
      at,
      body,
      JSON.stringify({ headline, detail: sentence, spoken: "" }),
      threadId,
      staged?.failed ? 1 : 0,
      at,
      at,
    );
    inheritFavorite(db, { id, threadId });
    inheritTopic(db, { id, threadId });
    db.query(
      `INSERT INTO posts (memo_id, caller, key, hash, sender, quiet, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)`,
    ).run(id, caller, key, hash, from, quiet ? 1 : 0, at);
    insertReplyAssets(db, id, staged?.assets ?? []);
    insertReplyArtifacts(db, id, staged?.artifacts ?? []);
    return { post: { id, conversationId: threadId, createdAt: at }, hash, created: true };
  });

  return {
    findByKey,
    create,

    countSince,

    markRead(threadId) {
      const result = db
        .query(
          `UPDATE threads SET read_seq = (SELECT max(seq) FROM memos WHERE thread_id = threads.id)
           WHERE id = ? AND EXISTS (SELECT 1 FROM posts p JOIN memos m ON m.id = p.memo_id
             WHERE m.thread_id = threads.id AND m.deleted_at IS NULL AND m.seq > threads.read_seq)`,
        )
        .run(threadId);
      return result.changes > 0;
    },
  };
}
