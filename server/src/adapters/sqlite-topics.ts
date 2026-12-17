import type { Database } from "bun:sqlite";
import type { TopicStore } from "../topic/store.js";
import type { Topic, TopicView } from "../topic/topic.js";
import { migrate } from "./sqlite.js";

interface TopicRow {
  id: string;
  name: string;
  emoji: string;
  position: number;
  created_at: string;
  updated_at: string;
}

interface TopicViewRow extends TopicRow {
  n: number;
  last_at: string | null;
}

const toTopic = (row: TopicRow): Topic => ({
  id: row.id,
  name: row.name,
  emoji: row.emoji,
  order: row.position,
  createdAt: row.created_at,
  updatedAt: row.updated_at,
});

const SUGGESTABLE = `SELECT 1 FROM memos m
  WHERE m.id = ? AND m.deleted_at IS NULL AND m.topic_dismissed = 0 AND m.suggested_topic_id IS NULL
    AND m.topic_id IS NULL
    AND (m.thread_id IS NULL OR NOT EXISTS (SELECT 1 FROM memos o WHERE o.thread_id = m.thread_id AND o.deleted_at IS NULL
      AND (o.seq < m.seq OR o.topic_id IS NOT NULL OR o.topic_dismissed = 1 OR o.suggested_topic_id IS NOT NULL)))`;

/**
 * Topics over the same database as the memo store (`createSqliteMemoStore`, whose migration adds the tables). A conversation is the
 * memos sharing a `thread_id`; a memo with none is a conversation of its own.
 */
export function createSqliteTopicStore(params: { db: Database }): TopicStore {
  const { db } = params;
  migrate(db);

  const suggestable = (memoId: string) => db.query(SUGGESTABLE).get(memoId) !== null;

  /** The memo's thread, null for a live memo with none; undefined when the memo is unknown or deleted. */
  const threadOf = (memoId: string) =>
    db
      .query<{ thread_id: string | null }, [string]>(
        "SELECT thread_id FROM memos WHERE id = ? AND deleted_at IS NULL",
      )
      .get(memoId)?.thread_id;

  // A conversation is the memo and every memo (live or deleted) of its thread; `thread_id = NULL` matches nothing.
  const UNIT = "(id = ? OR thread_id = ?)";

  const file = db.transaction((memoId: string, topicId: string, at: string): boolean => {
    const threadId = threadOf(memoId);
    if (threadId === undefined) return false;
    db.query(
      `UPDATE memos SET topic_id = ?, topic_left_at = NULL, suggested_topic_id = NULL, updated_at = ? WHERE ${UNIT}`,
    ).run(topicId, at, memoId, threadId);
    return true;
  });

  const remove = db.transaction(
    (memoId: string, topicId: string, at: string): "released" | "dismissed" | "none" | null => {
      const threadId = threadOf(memoId);
      if (threadId === undefined) return null;
      const own = db
        .query<{ topic_id: string | null; suggested_topic_id: string | null }, [string]>(
          "SELECT topic_id, suggested_topic_id FROM memos WHERE id = ?",
        )
        .get(memoId);
      if (own?.topic_id === topicId) {
        db.query(
          `UPDATE memos SET topic_id = NULL, topic_left_at = ?, updated_at = ? WHERE topic_id = ? AND ${UNIT}`,
        ).run(at, at, topicId, memoId, threadId);
        return "released";
      }
      if (own?.suggested_topic_id === topicId) {
        db.query(
          `UPDATE memos SET suggested_topic_id = NULL, topic_dismissed = 1, updated_at = ? WHERE ${UNIT}`,
        ).run(at, memoId, threadId);
        return "dismissed";
      }
      return "none";
    },
  );

  const suggest = db.transaction((memoId: string, topicId: string): boolean => {
    if (!db.query("SELECT 1 FROM topics WHERE id = ?").get(topicId) || !suggestable(memoId)) {
      return false;
    }
    const threadId = threadOf(memoId) ?? null;
    db.query(`UPDATE memos SET suggested_topic_id = ? WHERE topic_id IS NULL AND ${UNIT}`).run(
      topicId,
      memoId,
      threadId,
    );
    return true;
  });

  const deleteTopic = db.transaction((id: string, at: string): boolean => {
    const gone = db.query("DELETE FROM topics WHERE id = ?").run(id);
    if (gone.changes === 0) return false;
    db.query(
      "UPDATE memos SET topic_id = NULL, topic_left_at = ?, updated_at = ? WHERE topic_id = ?",
    ).run(at, at, id);
    db.query("UPDATE memos SET suggested_topic_id = NULL WHERE suggested_topic_id = ?").run(id);
    return true;
  });

  return {
    list() {
      return db
        .query<TopicViewRow, []>(
          `SELECT t.*,
             (SELECT count(DISTINCT COALESCE(m.thread_id, m.id)) FROM memos m WHERE m.topic_id = t.id AND m.deleted_at IS NULL) AS n,
             (SELECT max(m.created_at) FROM memos m WHERE m.topic_id = t.id AND m.deleted_at IS NULL) AS last_at
           FROM topics t ORDER BY t.position, t.created_at, t.id`,
        )
        .all()
        .map((row): TopicView => ({ ...toTopic(row), count: row.n, lastActivityAt: row.last_at }));
    },

    get(id) {
      const row = db.query<TopicRow, [string]>("SELECT * FROM topics WHERE id = ?").get(id);
      return row ? toTopic(row) : null;
    },

    nextOrder() {
      const row = db
        .query<{ top: number | null }, []>("SELECT max(position) AS top FROM topics")
        .get();
      return row?.top == null ? 0 : row.top + 1;
    },

    insert(topic) {
      db.query(
        "INSERT INTO topics (id, name, emoji, position, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
      ).run(topic.id, topic.name, topic.emoji, topic.order, topic.createdAt, topic.updatedAt);
    },

    update(topic) {
      return (
        db
          .query("UPDATE topics SET name = ?, emoji = ?, position = ?, updated_at = ? WHERE id = ?")
          .run(topic.name, topic.emoji, topic.order, topic.updatedAt, topic.id).changes === 1
      );
    },

    delete: ({ id, at }) => deleteTopic(id, at),
    file: ({ memoId, topicId, at }) => file(memoId, topicId, at),
    remove: ({ memoId, topicId, at }) => remove(memoId, topicId, at),
    suggestable,
    suggest: ({ memoId, topicId }) => suggest(memoId, topicId),
  };
}
