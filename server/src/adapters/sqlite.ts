import type { Database } from "bun:sqlite";
import { openSqlite } from "basalt-server/sqlite";
import { z } from "zod";
import { MemoError } from "../memo/errors.js";
import {
  groupReplyBlocks,
  REPLY_ASK_INDEX,
  STEPS,
  isOptionalStep,
  stateAfter,
  stateBefore,
  stepsFrom,
  type Memo,
  type MemoColumnPatch,
  type MemoImage,
  type MemoMode,
  type MemoState,
  type ArtifactListItem,
  type ReplyArtifact,
  type ReplyAsset,
  type Step,
  type StepRecord,
  type Summary,
  type ThreadUpsert,
} from "../memo/memo.js";
import type { MemoStore, StagedReplyAssets, ThreadStore } from "../memo/store.js";
import type { ToolStep } from "../memo/step-label.js";
import type { Clock } from "../ports/clock.js";
import { log } from "../telemetry/log.js";
import { MIGRATIONS, summaryHeadline } from "./sqlite-migrations.js";
import { correctedMatch, ftsMatch, type VocabTerm } from "./fts-search.js";
import { createSqliteThreadStore } from "./sqlite-threads.js";

/** Opens the data file with WAL, a 10 s busy timeout and foreign keys on. Tests pass `:memory:`. */
export function openDatabase(path: string): Database {
  return openSqlite(path);
}

/** Applies the migrations beyond `PRAGMA user_version`, each in its own transaction. */
export function migrate(db: Database, migrations: readonly string[] = MIGRATIONS): void {
  const row = db.query<{ user_version: number }, []>("PRAGMA user_version").get();
  const current = row?.user_version ?? 0;
  for (let version = current; version < migrations.length; version++) {
    const sql = migrations[version];
    if (!sql) continue;
    db.transaction(() => {
      db.exec(sql);
      db.exec(`PRAGMA user_version = ${version + 1}`);
    })();
  }
}

interface MemoRow {
  seq: number;
  id: string;
  mode: MemoMode;
  device: string;
  started_at: string;
  state: string;
  failed_step: string | null;
  error: string | null;
  segment_count: number | null;
  audio_seconds: number | null;
  transcript: string | null;
  route: string | null;
  destination_ref: string | null;
  reply_text: string | null;
  summary_json: string | null;
  transcript_gist: string | null;
  thread_id: string | null;
  preset: string | null;
  kind: string | null;
  /** The headline of Hermes's iris block, NULL before `act` and when the reply carried none. */
  hermes_headline: string | null;
  /** The tool names of the turn as a JSON array of strings, NULL before `act`. */
  actions_json: string | null;
  /** The steps of the turn as a JSON array of `ToolStep`, NULL before `act` and on memos from before steps were kept. */
  activity_json: string | null;
  /** The memo's pictures as a JSON array of `MemoImage`, NULL for a memo without. */
  images_json: string | null;
  done: number;
  favorite: number;
  archived_at: string | null;
  topic_id: string | null;
  suggested_topic_id: string | null;
  deleted_at: string | null;
  created_at: string;
  updated_at: string;
  /** The memo's `reply_assets` rows as a JSON array (`REPLY_ASSETS_JSON`), `[]` when it has none. */
  reply_assets_json: string;
  /** The memo's `reply_artifacts` rows as a JSON array (`REPLY_ARTIFACTS_JSON`), `[]` when it has none. */
  reply_artifacts_json: string;
  /** The id of the memo's ask of origin `reply` (`REPLY_ASK_ID`), NULL when it has none. */
  reply_ask_id: string | null;
  /** The sender of the post the memo is (`POST_FROM`), NULL for a turn of the owner. */
  post_from: string | null;
  post_quiet: number;
}

interface ReplyArtifactRow {
  id: string;
  kind: string;
  artifact_index: number;
  title: string | null;
  format: string | null;
  bytes: number;
}

interface ArtifactRow {
  asset_id: string;
  kind: string;
  format: string | null;
  own_title: string | null;
  headline: string | null;
  thread_title: string | null;
  memo_id: string;
  thread_id: string | null;
  seq: number;
  created_at: string;
  favorite: number;
}

/** SQLite's `lower()` folds ASCII only, so the capital umlauts are folded by hand. */
const lowered = (sql: string) =>
  `replace(replace(replace(lower(${sql}), 'Ä', 'ä'), 'Ö', 'ö'), 'Ü', 'ü')`;

const toArtifactListItem = (row: ArtifactRow): ArtifactListItem => ({
  memoId: row.memo_id,
  threadId: row.thread_id,
  assetId: row.asset_id,
  kind: row.kind as ArtifactListItem["kind"],
  format: row.format as ArtifactListItem["format"],
  title: row.own_title ?? row.headline,
  threadTitle: row.thread_title,
  createdAt: row.created_at,
  favorite: row.favorite === 1,
});

const toReplyArtifact = (row: ReplyArtifactRow): ReplyArtifact => ({
  id: row.id,
  index: row.artifact_index,
  kind: row.kind as ReplyArtifact["kind"],
  title: row.title,
  format: row.format as ReplyArtifact["format"],
  bytes: row.bytes,
});

interface ReplyAssetRow {
  id: string;
  block_index: number;
  format: string;
  scheme: string;
  width: number;
  height: number;
}

const toReplyAsset = (row: ReplyAssetRow): ReplyAsset => ({
  id: row.id,
  block: row.block_index,
  format: row.format as ReplyAsset["format"],
  scheme: row.scheme as ReplyAsset["scheme"],
  width: row.width,
  height: row.height,
});

interface StepRow {
  step: string;
  status: string;
  started_at: string;
  finished_at: string | null;
  error: string | null;
  usage_json: string | null;
  cost_usd: number | null;
  attempts: number;
}

const SummarySchema = z.object({ headline: z.string(), detail: z.string(), spoken: z.string() });

/** A stored summary that no longer parses is dropped (null) with a warning, never thrown. */
function parseSummary(row: MemoRow): Summary | null {
  if (row.summary_json === null) return null;
  try {
    const parsed = SummarySchema.safeParse(JSON.parse(row.summary_json));
    if (parsed.success) return parsed.data;
    log("memo.summary_invalid", { memo_id: row.id, error: parsed.error.message });
  } catch (err) {
    log("memo.summary_invalid", { memo_id: row.id, error: String(err) });
  }
  return null;
}

const ActionsSchema = z.array(z.string());

/** Like the summary: a stored list that no longer parses reads as none, with a warning. */
function parseActions(row: MemoRow): string[] {
  if (row.actions_json === null) return [];
  try {
    const parsed = ActionsSchema.safeParse(JSON.parse(row.actions_json));
    if (parsed.success) return parsed.data;
    log("memo.actions_invalid", { memo_id: row.id, error: parsed.error.message });
  } catch (err) {
    log("memo.actions_invalid", { memo_id: row.id, error: String(err) });
  }
  return [];
}

const ActivitySchema = z.array(
  z.object({
    step: z.number().int(),
    tool: z.string(),
    state: z.enum(["started", "done", "failed"]),
    title: z.string(),
    detail: z.string().optional(),
    ms: z.number().optional(),
  }),
);

/** Like the actions: a stored list that no longer parses reads as none, with a warning (never the steps themselves). */
function parseActivity(row: MemoRow): ToolStep[] {
  if (row.activity_json === null) return [];
  try {
    const parsed = ActivitySchema.safeParse(JSON.parse(row.activity_json));
    if (parsed.success) {
      return parsed.data.map(({ detail, ms, ...step }) => ({
        ...step,
        ...(detail !== undefined && { detail }),
        ...(ms !== undefined && { ms }),
      }));
    }
    log("memo.activity_invalid", { memo_id: row.id, error: parsed.error.message });
  } catch (err) {
    log("memo.activity_invalid", { memo_id: row.id, error: String(err) });
  }
  return [];
}

/** The column value of a memo's pictures: NULL for none, so a memo without keeps today's row. */
const imagesJson = (images: readonly MemoImage[] | undefined) =>
  images && images.length > 0 ? JSON.stringify(images) : null;

const ImagesSchema = z.array(z.object({ id: z.string(), width: z.number(), height: z.number() }));

/** A stored list that no longer parses reads as no pictures, with a warning (never the ids). */
function parseImages(row: MemoRow): MemoImage[] {
  if (row.images_json === null) return [];
  try {
    const parsed = ImagesSchema.safeParse(JSON.parse(row.images_json));
    if (parsed.success) return parsed.data;
    log("memo.images_invalid", { memo_id: row.id, error: parsed.error.message });
  } catch (err) {
    log("memo.images_invalid", { memo_id: row.id, error: String(err) });
  }
  return [];
}

const ReplyAssetsSchema = z.array(
  z.object({
    id: z.string(),
    block_index: z.number(),
    format: z.enum(["svg", "png"]),
    scheme: z.enum(["light", "dark"]),
    width: z.number(),
    height: z.number(),
  }),
);

/** Like the summary: rows that no longer parse drop the blocks (the reply stays plain markdown) with a warning, never a failed read. */
function parseReplyBlocks(row: MemoRow) {
  try {
    const parsed = ReplyAssetsSchema.safeParse(JSON.parse(row.reply_assets_json));
    if (parsed.success) return groupReplyBlocks(parsed.data.map(toReplyAsset));
    log("memo.reply_assets_invalid", { memo_id: row.id, error: parsed.error.message });
  } catch (err) {
    log("memo.reply_assets_invalid", { memo_id: row.id, error: String(err) });
  }
  return [];
}

const ReplyArtifactsSchema = z.array(
  z.object({
    id: z.string(),
    kind: z.enum(["show", "doc"]),
    artifact_index: z.number(),
    title: z.string().nullable(),
    format: z.enum(["markdown", "html"]).nullable(),
    bytes: z.number(),
  }),
);

/** Like the blocks: rows that no longer parse drop the artifacts (their fences stay code blocks) with a warning. */
function parseReplyArtifacts(row: MemoRow): ReplyArtifact[] {
  try {
    const parsed = ReplyArtifactsSchema.safeParse(JSON.parse(row.reply_artifacts_json));
    if (parsed.success) {
      return parsed.data
        .map(toReplyArtifact)
        .toSorted((a, b) => (a.kind === b.kind ? a.index - b.index : a.kind === "show" ? -1 : 1));
    }
    log("memo.reply_artifacts_invalid", { memo_id: row.id, error: parsed.error.message });
  } catch (err) {
    log("memo.reply_artifacts_invalid", { memo_id: row.id, error: String(err) });
  }
  return [];
}

const toMemo = (row: MemoRow): Memo => ({
  id: row.id,
  mode: row.mode,
  device: row.device,
  startedAt: row.started_at,
  state: row.state as MemoState,
  failedStep: row.failed_step as Step | null,
  error: row.error,
  segmentCount: row.segment_count,
  audioSeconds: row.audio_seconds,
  transcript: row.transcript,
  route: row.route,
  destinationRef: row.destination_ref,
  replyText: row.reply_text,
  from: row.post_from,
  quiet: row.post_quiet === 1,
  replyBlocks: parseReplyBlocks(row),
  replyArtifacts: parseReplyArtifacts(row),
  replyAsk: row.reply_ask_id === null ? null : { askId: row.reply_ask_id, index: REPLY_ASK_INDEX },
  summary: parseSummary(row),
  transcriptGist: row.transcript_gist,
  threadId: row.thread_id,
  preset: row.preset,
  kind: row.kind,
  hermesHeadline: row.hermes_headline,
  actions: parseActions(row),
  activity: parseActivity(row),
  images: parseImages(row),
  done: row.done === 1,
  favorite: row.favorite === 1,
  archivedAt: row.archived_at,
  topicId: row.topic_id,
  suggestedTopicId: row.suggested_topic_id,
  deletedAt: row.deleted_at,
  createdAt: row.created_at,
  updatedAt: row.updated_at,
});

const REPLY_ASSETS_JSON = `(SELECT json_group_array(json_object(
    'id', a.id, 'block_index', a.block_index, 'format', a.format, 'scheme', a.scheme, 'width', a.width, 'height', a.height))
  FROM reply_assets a WHERE a.memo_id = memos.id)`;

const REPLY_ARTIFACTS_JSON = `(SELECT json_group_array(json_object(
    'id', r.id, 'kind', r.kind, 'artifact_index', r.artifact_index, 'title', r.title, 'format', r.format, 'bytes', r.bytes))
  FROM reply_artifacts r WHERE r.memo_id = memos.id)`;

const REPLY_ASK_ID = `(SELECT a.id FROM asks a WHERE a.origin = 'reply' AND a.memo_id = memos.id LIMIT 1)`;

const POST_FROM = `(SELECT p.sender FROM posts p WHERE p.memo_id = memos.id)`;
const POST_QUIET = `EXISTS (SELECT 1 FROM posts p WHERE p.memo_id = memos.id AND p.quiet = 1)`;

/** `SELECT` list for a memo row: the columns, the reply's rendered blocks, its artifacts and its ask. */
const MEMO_SELECT = `memos.*, ${REPLY_ASSETS_JSON} AS reply_assets_json, ${REPLY_ARTIFACTS_JSON} AS reply_artifacts_json,
  ${REPLY_ASK_ID} AS reply_ask_id, ${POST_FROM} AS post_from, ${POST_QUIET} AS post_quiet`;

/** The memo is the newest live one of its thread, or has no thread. */
const NEWEST_OF_THREAD = `(memos.thread_id IS NULL OR memos.seq = (SELECT max(newest.seq) FROM memos newest
  WHERE newest.thread_id = memos.thread_id AND newest.deleted_at IS NULL))`;

/** The memo or a live memo of its thread is a favorite. */
const ANY_FAVORITE_OF_THREAD = `(memos.favorite = 1 OR (memos.thread_id IS NOT NULL AND EXISTS (SELECT 1 FROM memos fav
  WHERE fav.thread_id = memos.thread_id AND fav.deleted_at IS NULL AND fav.favorite = 1)))`;

/**
 * The memo or a live memo of its thread is in a topic: a conversation filed anywhere is exempt from the retention sweep, like a
 * favorite. `LEFT_TOPIC_AT` is when the memo's conversation last left one (the newest of its live memos).
 */
const ANY_TOPIC_OF_THREAD = `(memos.topic_id IS NOT NULL OR (memos.thread_id IS NOT NULL AND EXISTS (SELECT 1 FROM memos filed
  WHERE filed.thread_id = memos.thread_id AND filed.deleted_at IS NULL AND filed.topic_id IS NOT NULL)))`;
const LEFT_TOPIC_AT = `COALESCE((SELECT max(left_at.topic_left_at) FROM memos left_at
  WHERE left_at.thread_id = memos.thread_id AND left_at.deleted_at IS NULL), memos.topic_left_at)`;

/** Column behind each patchable memo field. */
const PATCH_COLUMNS = {
  audioSeconds: "audio_seconds",
  transcript: "transcript",
  destinationRef: "destination_ref",
  replyText: "reply_text",
  summary: "summary_json",
  transcriptGist: "transcript_gist",
  threadId: "thread_id",
  kind: "kind",
  hermesHeadline: "hermes_headline",
  actions: "actions_json",
  activity: "activity_json",
} as const satisfies Record<keyof MemoColumnPatch, string>;

/** The data columns a step writes, cleared when the step is re-run. */
const STEP_COLUMNS: Partial<Record<Step, (keyof MemoColumnPatch)[]>> = {
  transcribe: ["audioSeconds", "transcript"],
  act: ["destinationRef", "replyText", "kind", "hermesHeadline", "actions", "activity"],
  summarize: ["summary", "transcriptGist"],
};

const toStepRecord = (row: StepRow): StepRecord => ({
  step: row.step as Step,
  status: row.status as StepRecord["status"],
  startedAt: row.started_at,
  finishedAt: row.finished_at,
  error: row.error,
  usage: row.usage_json === null ? null : (JSON.parse(row.usage_json) as unknown),
  costUsd: row.cost_usd,
  attempts: row.attempts,
});

/** A memo that continues a conversation with a favorite turn is a favorite itself, so the conversation stays one when a reply makes it the newest. */
export function inheritFavorite(
  db: Database,
  params: { id: string; threadId: string | undefined },
) {
  if (params.threadId === undefined) return;
  db.query(
    `UPDATE memos SET favorite = 1 WHERE id = ? AND EXISTS (SELECT 1 FROM memos o
       WHERE o.thread_id = ? AND o.id <> ? AND o.deleted_at IS NULL AND o.favorite = 1)`,
  ).run(params.id, params.threadId, params.id);
}

/** A memo that continues a conversation is filed where it is (and carries its refused suggestion), so a topic always holds a whole thread. */
export function inheritTopic(db: Database, params: { id: string; threadId: string | undefined }) {
  if (params.threadId === undefined) return;
  db.query(
    `UPDATE memos SET topic_id = o.topic_id, topic_left_at = o.topic_left_at, suggested_topic_id = o.suggested_topic_id,
       topic_dismissed = o.topic_dismissed
     FROM (SELECT topic_id, topic_left_at, suggested_topic_id, topic_dismissed FROM memos
           WHERE thread_id = ? AND id <> ? AND deleted_at IS NULL ORDER BY seq DESC LIMIT 1) o
     WHERE memos.id = ?`,
  ).run(params.threadId, params.id, params.id);
}

export function insertReplyAssets(db: Database, id: string, assets: readonly ReplyAsset[]) {
  const insert = db.query(
    `INSERT INTO reply_assets (memo_id, id, block_index, format, scheme, width, height)
     VALUES (?, ?, ?, ?, ?, ?, ?)`,
  );
  for (const a of assets) insert.run(id, a.id, a.block, a.format, a.scheme, a.width, a.height);
}

export function insertReplyArtifacts(
  db: Database,
  id: string,
  artifacts: readonly ReplyArtifact[],
) {
  const insert = db.query(
    `INSERT INTO reply_artifacts (memo_id, id, kind, artifact_index, title, format, bytes)
     VALUES (?, ?, ?, ?, ?, ?, ?)`,
  );
  for (const a of artifacts) insert.run(id, a.id, a.kind, a.index, a.title, a.format, a.bytes);
}

export function createSqliteMemoStore({ db, clock }: { db: Database; clock: Clock }): MemoStore {
  db.exec("PRAGMA foreign_keys = ON");
  migrate(db);

  const stamp = () => clock.now().toISOString();
  const memoById = (id: string) =>
    db.query<MemoRow, [string]>(`SELECT ${MEMO_SELECT} FROM memos WHERE id = ?`).get(id);

  const markStepFailed = db.transaction(
    (id: string, step: Step, from: MemoState, error: string): boolean => {
      const at = stamp();
      const moved = db
        .query(
          "UPDATE memos SET state = 'failed', failed_step = ?, error = ?, updated_at = ? WHERE id = ? AND state = ?",
        )
        .run(step, error, at, id, from);
      if (moved.changes === 0) return false;
      db.query(
        "UPDATE memo_steps SET status = 'failed', finished_at = ?, error = ? WHERE memo_id = ? AND step = ?",
      ).run(at, error, id, step);
      return true;
    },
  );

  const skipStep = db.transaction((id: string, step: Step, from: MemoState, error: string) => {
    if (!isOptionalStep(step)) throw new Error(`step ${step} is not optional`);
    const at = stamp();
    const moved = db
      .query("UPDATE memos SET state = ?, updated_at = ? WHERE id = ? AND state = ?")
      .run(stateAfter(step), at, id, from);
    if (moved.changes === 0) return false;
    db.query(
      "UPDATE memo_steps SET status = 'failed', finished_at = ?, error = ? WHERE memo_id = ? AND step = ?",
    ).run(at, error, id, step);
    return true;
  });

  const resetForRetry = db.transaction((id: string, from: Step) => {
    const mode = memoById(id)?.mode;
    if (mode === undefined) return false;
    // A failed memo, or a finished one whose optional step failed on the way (`from` is that step), or whose summarize
    // was left without a summary by late work that never landed (a restart cut it).
    const reset = db
      .query(
        `UPDATE memos SET state = ?, failed_step = NULL, error = NULL, updated_at = ? WHERE id = ?
           AND (state = 'failed' OR (state = 'notified' AND EXISTS (
             SELECT 1 FROM memo_steps WHERE memo_id = memos.id AND step = ?
               AND (status = 'failed' OR (status = 'done' AND step = 'summarize' AND summary_json IS NULL)))))`,
      )
      .run(stateBefore({ step: from, mode }), stamp(), id, from);
    if (reset.changes === 0) return false;
    const cleared = stepsFrom(from);
    const columns = cleared
      .flatMap((step) => STEP_COLUMNS[step] ?? [])
      .map((f) => PATCH_COLUMNS[f]);
    if (columns.length > 0) {
      db.query(`UPDATE memos SET ${columns.map((c) => `${c} = NULL`).join(", ")} WHERE id = ?`).run(
        id,
      );
    }
    // `route` is the destination of a memo from before Hermes decided: re-running into Hermes must not keep the stale chip.
    if (cleared.includes("act")) {
      db.query("UPDATE memos SET route = NULL WHERE id = ?").run(id);
    }
    // `act` set the memo's own session; a memo created to continue a thread keeps its thread (its `thread_id` is never its id).
    if (cleared.includes("act")) {
      // A transcript's first memo is the thread's own id by design and no `act` ever ran for it: its `thread_id` stays.
      const ownThread = db
        .query(
          `UPDATE memos SET thread_id = NULL WHERE id = ? AND thread_id = id
             AND NOT EXISTS (SELECT 1 FROM threads t WHERE t.id = memos.id AND t.kind = 'transcript')`,
        )
        .run(id);
      // The session `act` opened is gone with it: no thread row may list an empty conversation.
      if (ownThread.changes > 0) {
        db.query(
          "DELETE FROM threads WHERE id = ? AND NOT EXISTS (SELECT 1 FROM memos m WHERE m.thread_id = threads.id)",
        ).run(id);
      }
      // The reply they were rendered from is gone; their files go with the next render or the purge.
      db.query("DELETE FROM reply_assets WHERE memo_id = ?").run(id);
      db.query("DELETE FROM reply_artifacts WHERE memo_id = ?").run(id);
      db.query("UPDATE memos SET reply_assets_failed = 0 WHERE id = ?").run(id);
    }
    db.query(
      `DELETE FROM memo_steps WHERE memo_id = ? AND step IN (${cleared.map(() => "?").join(",")})`,
    ).run(id, ...cleared);
    return true;
  });

  /** Creates the thread, or bumps `updated_at` and `last_memo_id` of an existing one (its kind and title stay). The memo's `thread_id` is a patched column. */
  const upsertThread = (memoId: string, at: string, thread: ThreadUpsert) => {
    db.query(
      `INSERT INTO threads (id, kind, title, preset, created_at, updated_at, last_memo_id)
       VALUES (?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT (id) DO UPDATE SET updated_at = excluded.updated_at, last_memo_id = excluded.last_memo_id,
         preset = COALESCE(excluded.preset, threads.preset)`,
    ).run(thread.id, thread.kind, thread.title, thread.preset ?? null, at, at, memoId);
  };

  const startTranscriptThread = db.transaction((params: { id: string; title: string }): boolean => {
    const memo = db
      .query<{ created_at: string; thread_id: string | null }, [string]>(
        "SELECT created_at, thread_id FROM memos WHERE id = ?",
      )
      .get(params.id);
    if (!memo) return false;
    const at = stamp();
    db.query(
      `INSERT OR IGNORE INTO threads (id, kind, title, created_at, updated_at, last_memo_id)
       VALUES (?, 'transcript', ?, ?, ?, ?)`,
    ).run(params.id, params.title, memo.created_at, at, params.id);
    db.query("UPDATE memos SET thread_id = id WHERE id = ? AND thread_id IS NULL").run(params.id);
    return true;
  });

  /** A part created into a transcript thread is its newest memo: `act` moves a Hermes thread, nothing runs it for a transcript. */
  const touchTranscriptThread = (params: {
    threadId: string | undefined;
    memoId: string;
    at: string;
  }) => {
    if (params.threadId === undefined) return;
    db.query(
      "UPDATE threads SET updated_at = ?, last_memo_id = ? WHERE id = ? AND kind = 'transcript'",
    ).run(params.at, params.memoId, params.threadId);
  };

  /** Reply assets awaiting their reply's commit, by memo (`MemoStore.stageReplyAssets`). */
  const stagedAssets = new Map<string, StagedReplyAssets>();

  const openThread = db.transaction(
    ({ memoId, thread }: Parameters<MemoStore["openThread"]>[0]): boolean => {
      const at = stamp();
      const moved = db
        .query("UPDATE memos SET thread_id = ? WHERE id = ? AND thread_id IS NULL")
        .run(thread.id, memoId);
      if (moved.changes === 0) return false;
      upsertThread(memoId, at, thread);
      return true;
    },
  );

  const completeStep = db.transaction(
    (input: Parameters<MemoStore["completeStep"]>[0]): boolean => {
      const { id, step, from, to, usage, costUsd, patch } = input;
      const at = stamp();
      const moved = db
        .query("UPDATE memos SET state = ?, updated_at = ? WHERE id = ? AND state = ?")
        .run(to, at, id, from);
      // A lost compare-and-set changes nothing: the rows of an earlier committed reply stay.
      if (moved.changes === 0) return false;
      // A committed reply brings its own assets (rendered before this commit) or none: the rows of the reply it replaces go.
      const replyText = patch?.replyText;
      if (replyText !== undefined) {
        const staged = stagedAssets.get(id);
        const own = staged?.replyText === replyText ? staged : undefined;
        db.query("DELETE FROM reply_assets WHERE memo_id = ?").run(id);
        insertReplyAssets(db, id, own?.assets ?? []);
        db.query("DELETE FROM reply_artifacts WHERE memo_id = ?").run(id);
        insertReplyArtifacts(db, id, own?.artifacts ?? []);
        db.query("UPDATE memos SET reply_assets_failed = ? WHERE id = ?").run(
          own?.failed ? 1 : 0,
          id,
        );
      }
      db.query(
        `UPDATE memo_steps SET status = 'done', finished_at = ?, error = NULL, usage_json = ?, cost_usd = ?
         WHERE memo_id = ? AND step = ?`,
      ).run(at, usage === undefined ? null : JSON.stringify(usage), costUsd ?? null, id, step);
      if (patch?.thread) upsertThread(id, at, patch.thread);
      // A transcript thread is titled by its first memo's headline, so a summary that lands after the promotion renames it.
      if (step === "summarize" && patch?.summary) {
        db.query("UPDATE threads SET title = ? WHERE id = ? AND kind = 'transcript'").run(
          patch.summary.headline,
          id,
        );
      }
      // A reported thread is also the memo's `thread_id`.
      writeColumns(id, patch?.thread ? { ...patch, threadId: patch.thread.id } : patch);
      return true;
    },
  );

  /** Writes the defined fields of a patch to the memo's columns. */
  const writeColumns = (id: string, columns: MemoColumnPatch | undefined) => {
    const fields = (Object.keys(PATCH_COLUMNS) as (keyof MemoColumnPatch)[]).filter(
      (field) => columns?.[field] !== undefined,
    );
    if (fields.length === 0) return;
    const values = fields.map((field) => {
      const value = columns?.[field];
      if (field !== "summary" && field !== "actions" && field !== "activity")
        return value as string | number | null;
      return value === null ? null : JSON.stringify(value);
    });
    db.query(
      `UPDATE memos SET ${fields.map((f) => `${PATCH_COLUMNS[f]} = ?`).join(", ")} WHERE id = ?`,
    ).run(...values, id);
  };

  /** The step's row as its late work found it: a late piece that failed turned it `failed`, and a sibling piece still lands. */
  const LATE_ROW = "memo_id = ? AND step = ? AND status IN ('done', 'failed') AND started_at = ?";

  const completeLate = db.transaction(
    (input: Parameters<MemoStore["completeLate"]>[0]): boolean => {
      const { id, step, startedAt, usage, costUsd, patch } = input;
      const at = stamp();
      const row = db
        .query(
          `UPDATE memo_steps SET usage_json = COALESCE(?, usage_json), cost_usd = COALESCE(?, cost_usd) WHERE ${LATE_ROW}`,
        )
        .run(
          usage === undefined ? null : JSON.stringify(usage),
          costUsd ?? null,
          id,
          step,
          startedAt,
        );
      if (row.changes === 0) return false;
      if (step === "summarize" && patch.summary) {
        db.query("UPDATE threads SET title = ? WHERE id = ? AND kind = 'transcript'").run(
          patch.summary.headline,
          id,
        );
      }
      writeColumns(id, patch);
      db.query("UPDATE memos SET updated_at = ? WHERE id = ?").run(at, id);
      return true;
    },
  );

  const failLate = db.transaction((input: Parameters<MemoStore["failLate"]>[0]): boolean => {
    const { id, step, startedAt, error } = input;
    const at = stamp();
    const row = db
      .query(
        `UPDATE memo_steps SET status = 'failed', finished_at = ?, error = ? WHERE ${LATE_ROW} AND status = 'done'`,
      )
      .run(at, error, id, step, startedAt);
    if (row.changes === 0) return false;
    db.query("UPDATE memos SET updated_at = ? WHERE id = ?").run(at, id);
    return true;
  });

  const attachReplyAssets = db.transaction(
    (params: { id: string; replyText: string; assets: readonly ReplyAsset[] }): boolean => {
      const { id, replyText, assets } = params;
      const live = db
        .query("SELECT 1 FROM memos WHERE id = ? AND deleted_at IS NULL AND reply_text = ?")
        .get(id, replyText);
      if (!live || db.query("SELECT 1 FROM reply_assets WHERE memo_id = ?").get(id)) return false;
      insertReplyAssets(db, id, assets);
      return true;
    },
  );

  const purge = db.transaction((id: string): boolean => {
    const row = db
      .query<{ thread_id: string | null }, [string]>(
        "SELECT thread_id FROM memos WHERE id = ? AND deleted_at IS NOT NULL",
      )
      .get(id);
    if (!row) return false;
    // Children (steps, segments, decisions, activity tokens) go with the row by ON DELETE CASCADE.
    db.query("DELETE FROM memos WHERE id = ?").run(id);
    const threadId = row.thread_id;
    if (threadId !== null) {
      db.query(
        `UPDATE threads SET last_memo_id = (SELECT m.id FROM memos m WHERE m.thread_id = threads.id ORDER BY m.seq DESC LIMIT 1)
         WHERE id = ? AND last_memo_id = ?`,
      ).run(threadId, id);
      db.query(
        "DELETE FROM threads WHERE id = ? AND NOT EXISTS (SELECT 1 FROM memos m WHERE m.thread_id = threads.id)",
      ).run(threadId);
    }
    return true;
  });

  /** Every indexed term with the number of memos it occurs in. */
  const indexVocabulary = () =>
    db.query<VocabTerm, []>("SELECT term, doc FROM memo_fts_vocab").all();

  const memoStore: Omit<MemoStore, keyof ThreadStore> = {
    startTranscriptThread,
    openThread,

    createMemo: db.transaction(({ id, mode, device, startedAt, threadId, preset }) => {
      const at = stamp();
      const inserted = db
        .query(
          `INSERT INTO memos (id, mode, device, started_at, state, thread_id, preset, created_at, updated_at)
           VALUES (?, ?, ?, ?, 'receiving', ?, ?, ?, ?) ON CONFLICT (id) DO NOTHING`,
        )
        .run(id, mode, device, startedAt, threadId ?? null, preset ?? null, at, at);
      if (inserted.changes > 0) {
        touchTranscriptThread({ threadId, memoId: id, at });
        inheritFavorite(db, { id, threadId });
        inheritTopic(db, { id, threadId });
      }
      const row = memoById(id);
      if (!row) throw new Error(`memo ${id} vanished after insert`);
      return { memo: toMemo(row), created: inserted.changes > 0 };
    }),

    createTextMemo: db.transaction(
      ({ id, mode, device, startedAt, text, threadId, preset, images }) => {
        const at = stamp();
        const inserted = db
          .query(
            `INSERT INTO memos (id, mode, device, started_at, state, transcript, thread_id, preset, images_json, created_at, updated_at)
           VALUES (?, ?, ?, ?, 'transcribed', ?, ?, ?, ?, ?, ?) ON CONFLICT (id) DO NOTHING`,
          )
          .run(
            id,
            mode,
            device,
            startedAt,
            text,
            threadId ?? null,
            preset ?? null,
            imagesJson(images),
            at,
            at,
          );
        if (inserted.changes > 0) {
          touchTranscriptThread({ threadId, memoId: id, at });
          inheritFavorite(db, { id, threadId });
          inheritTopic(db, { id, threadId });
        }
        const row = memoById(id);
        if (!row) throw new Error(`memo ${id} vanished after insert`);
        return { memo: toMemo(row), created: inserted.changes > 0 };
      },
    ),

    getMemo(id) {
      const row = memoById(id);
      return row ? toMemo(row) : null;
    },

    listArtifacts({ limit, cursor, q }) {
      let after: { seq: number; assetId: string } | null = null;
      if (cursor) {
        const at = cursor.indexOf(":");
        const seq = Number(cursor.slice(0, at));
        const assetId = cursor.slice(at + 1);
        if (at < 1 || !Number.isInteger(seq) || seq < 1 || assetId === "") {
          throw new MemoError("bad_request", "invalid cursor");
        }
        after = { seq, assetId };
      }
      const headline = summaryHeadline("m");
      const where = ["m.deleted_at IS NULL"];
      const args: (string | number)[] = [];
      if (after) {
        where.push("(m.seq < ? OR (m.seq = ? AND r.id > ?))");
        args.push(after.seq, after.seq, after.assetId);
      }
      const term = q?.trim().toLowerCase() ?? "";
      if (term !== "") {
        where.push(
          `(instr(${lowered(`COALESCE(r.title, ${headline}, '')`)}, ?) > 0 OR instr(${lowered(`COALESCE(${headline}, '')`)}, ?) > 0)`,
        );
        args.push(term, term);
      }
      const rows = db
        .query<ArtifactRow, (string | number)[]>(
          `SELECT r.id AS asset_id, r.kind, r.format, r.title AS own_title, ${headline} AS headline, t.title AS thread_title,
            m.id AS memo_id, m.thread_id, m.seq, m.created_at, m.favorite
          FROM reply_artifacts r JOIN memos m ON m.id = r.memo_id
          LEFT JOIN threads t ON t.id = m.thread_id
          WHERE ${where.join(" AND ")}
          ORDER BY m.seq DESC, r.id ASC LIMIT ?`,
        )
        .all(...args, limit + 1);
      const page = rows.slice(0, limit);
      const last = page.at(-1);
      return {
        artifacts: page.map(toArtifactListItem),
        nextCursor: rows.length > limit && last ? `${last.seq}:${last.asset_id}` : null,
      };
    },

    listMemos({
      limit,
      cursor,
      q,
      kind,
      state,
      favorite,
      archived,
      thread,
      collapse,
      topic,
      transcripts,
    }) {
      let before: number | null = null;
      if (cursor) {
        before = Number(cursor);
        if (!Number.isInteger(before) || before < 1) {
          throw new MemoError("bad_request", "invalid cursor");
        }
      }
      const filters: string[] = [
        "memos.deleted_at IS NULL",
        archived ? "memos.archived_at IS NOT NULL" : "memos.archived_at IS NULL",
      ];
      const args: (string | number)[] = [];
      // One row per conversation: its newest live memo. A memo alone in its session, or with no thread yet, is its own row.
      if (collapse) filters.push(NEWEST_OF_THREAD);
      if (favorite) filters.push(collapse ? ANY_FAVORITE_OF_THREAD : "memos.favorite = 1");
      // A conversation: a thread with at least two live memos (a continued one) or with a post. Every acted memo has a session of its own.
      if (thread) {
        filters.push(
          `memos.thread_id IN (SELECT thread_id FROM memos LEFT JOIN posts ON posts.memo_id = memos.id
             WHERE thread_id IS NOT NULL AND deleted_at IS NULL
             GROUP BY thread_id HAVING count(*) >= 2 OR count(posts.memo_id) > 0)`,
        );
      }
      if (topic !== undefined) {
        filters.push("memos.topic_id = ?");
        args.push(topic);
      }
      if (transcripts)
        filters.push(
          transcripts === "only" ? "memos.mode = 'transcribe'" : "memos.mode <> 'transcribe'",
        );
      if (kind !== undefined) {
        filters.push("memos.kind = ?");
        args.push(kind);
      }
      if (state) {
        filters.push("memos.state = ?");
        args.push(state);
      }
      const match = q === undefined ? undefined : ftsMatch(q);
      if (match === null) filters.push("0");
      const search = (expression: string | undefined, upTo: number | null, max: number) => {
        const where = [...filters];
        const params = [...args];
        if (expression !== undefined) {
          if (collapse) {
            // A hit in any live turn lists the conversation.
            where.push(`(memos.seq IN (SELECT rowid FROM memo_fts WHERE memo_fts MATCH ?)
              OR memos.thread_id IN (SELECT hit.thread_id FROM memos hit WHERE hit.thread_id IS NOT NULL AND hit.deleted_at IS NULL
                AND hit.seq IN (SELECT rowid FROM memo_fts WHERE memo_fts MATCH ?)))`);
            params.push(expression, expression);
          } else {
            where.push("memos.seq IN (SELECT rowid FROM memo_fts WHERE memo_fts MATCH ?)");
            params.push(expression);
          }
        }
        if (upTo !== null) {
          where.push("memos.seq < ?");
          params.push(upTo);
        }
        return db
          .query<MemoRow, (string | number)[]>(
            `SELECT ${MEMO_SELECT} FROM memos WHERE ${where.join(" AND ")} ORDER BY seq DESC LIMIT ?`,
          )
          .all(...params, max);
      };
      const expression = match ?? undefined;
      let rows = search(expression, before, limit + 1);
      // An exact query with no hit at all (a later page of a hit list is not that) is retried with its misspelt words corrected.
      if (rows.length === 0 && expression !== undefined && q !== undefined) {
        const hadHits = before !== null && search(expression, null, 1).length > 0;
        const corrected = hadHits ? null : correctedMatch(q, indexVocabulary());
        if (corrected !== null) rows = search(corrected, before, limit + 1);
      }
      const page = rows.slice(0, limit);
      const last = page.at(-1);
      return {
        memos: page.map(toMemo),
        nextCursor: rows.length > limit && last ? String(last.seq) : null,
      };
    },

    recordSegment({ id, index, bytes, sha256 }) {
      const result = db
        .query(
          `INSERT INTO segments (memo_id, idx, bytes, sha256, received_at) VALUES (?, ?, ?, ?, ?)
           ON CONFLICT (memo_id, idx) DO NOTHING`,
        )
        .run(id, index, bytes, sha256, stamp());
      return result.changes === 1;
    },

    getSegment({ id, index }) {
      return db
        .query<{ bytes: number; sha256: string }, [string, number]>(
          "SELECT bytes, sha256 FROM segments WHERE memo_id = ? AND idx = ?",
        )
        .get(id, index);
    },

    listSegmentIndices(id) {
      return db
        .query<{ idx: number }, [string]>("SELECT idx FROM segments WHERE memo_id = ? ORDER BY idx")
        .all(id)
        .map((row) => row.idx);
    },

    countActiveTakes(since) {
      const row = db
        .query<{ n: number }, [string]>(
          `SELECT COUNT(*) AS n FROM memos m
           WHERE m.state = 'receiving' AND m.deleted_at IS NULL
             AND COALESCE((SELECT MAX(s.received_at) FROM segments s WHERE s.memo_id = m.id), m.created_at) >= ?`,
        )
        .get(since);
      return row?.n ?? 0;
    },

    markReceived({ id, segmentCount, preset, images }) {
      const result = db
        .query(
          "UPDATE memos SET state = 'received', segment_count = ?, preset = COALESCE(?, preset), images_json = COALESCE(?, images_json), updated_at = ? WHERE id = ? AND state = 'receiving' AND deleted_at IS NULL",
        )
        .run(segmentCount, preset ?? null, imagesJson(images), stamp(), id);
      return result.changes === 1;
    },

    listImageIds() {
      return db
        .query<{ images_json: string }, []>(
          "SELECT images_json FROM memos WHERE images_json IS NOT NULL",
        )
        .all()
        .flatMap((row) => {
          try {
            const parsed = ImagesSchema.safeParse(JSON.parse(row.images_json));
            return parsed.success ? parsed.data.map((image) => image.id) : [];
          } catch {
            // A row that does not parse names no pictures: `parseImages` logs it when the memo is read.
            return [];
          }
        });
    },

    markStepStarted({ id, step }) {
      db.query(
        `INSERT OR REPLACE INTO memo_steps (memo_id, step, status, started_at)
         VALUES (?, ?, 'running', ?)`,
      ).run(id, step, stamp());
    },

    markStepRetrying({ id, step, error }) {
      const result = db
        .query(
          "UPDATE memo_steps SET attempts = attempts + 1, error = ? WHERE memo_id = ? AND step = ? AND status = 'running'",
        )
        .run(error, id, step);
      if (result.changes !== 1) return null;
      return (
        db
          .query<{ attempts: number }, [string, string]>(
            "SELECT attempts FROM memo_steps WHERE memo_id = ? AND step = ?",
          )
          .get(id, step)?.attempts ?? null
      );
    },

    completeStep(input) {
      const text = input.patch?.replyText;
      const staged = stagedAssets.get(input.id);
      let won: boolean;
      try {
        won = completeStep(input);
      } catch (err) {
        // The transaction rolled back: the staged reply never commits, so its files must not be left behind.
        if (text !== undefined && staged?.replyText === text) {
          stagedAssets.delete(input.id);
          staged.onSettled("discarded");
        }
        throw err;
      }
      // The reply the staged assets were rendered for is settled either way; the rows were handled in the transaction.
      if (text !== undefined && staged?.replyText === text) {
        stagedAssets.delete(input.id);
        staged.onSettled(won ? "committed" : "discarded");
      }
      return won;
    },

    completeLate(input) {
      return completeLate(input);
    },

    failLate(input) {
      return failLate(input);
    },

    markStepFailed({ id, step, from, error }) {
      return markStepFailed(id, step, from, error);
    },

    skipStep({ id, step, from, error }) {
      return skipStep(id, step, from, error);
    },
    resetForRetry({ id, from }) {
      const reset = resetForRetry(id, from);
      // The transaction dropped the rows of a reply that is gone; no completeStep will settle its staged assets.
      const staged = stagedAssets.get(id);
      if (reset && staged && stepsFrom(from).includes("act")) {
        stagedAssets.delete(id);
        staged.onSettled("discarded");
      }
      return reset;
    },

    listStepRecords(id) {
      const order = STEPS.map((step, i) => `WHEN '${step}' THEN ${i}`).join(" ");
      return db
        .query<StepRow, [string]>(
          `SELECT * FROM memo_steps WHERE memo_id = ? ORDER BY CASE step ${order} END`,
        )
        .all(id)
        .map(toStepRecord);
    },

    setFlags({ id, done, favorite, archived }) {
      const sets: string[] = [];
      const args: (string | number)[] = [];
      const at = stamp();
      if (done !== undefined) {
        sets.push("done = ?");
        args.push(done ? 1 : 0);
      }
      if (favorite !== undefined) {
        sets.push("favorite = ?");
        args.push(favorite ? 1 : 0);
      }
      if (archived === true) {
        sets.push("archived_at = COALESCE(archived_at, ?)");
        args.push(at);
      } else if (archived === false) {
        sets.push("archived_at = NULL");
      }
      if (sets.length === 0) return memoById(id) !== null;
      const result = db
        .query(
          `UPDATE memos SET ${sets.join(", ")}, updated_at = ? WHERE id = ? AND deleted_at IS NULL`,
        )
        .run(...args, at, id);
      return result.changes === 1;
    },

    markDeleted({ id, at }) {
      db.query(
        "UPDATE memos SET deleted_at = ?, updated_at = ? WHERE id = ? AND deleted_at IS NULL",
      ).run(at, stamp(), id);
      return memoById(id) !== null;
    },

    restore(id) {
      const result = db
        .query(
          "UPDATE memos SET deleted_at = NULL, updated_at = ? WHERE id = ? AND deleted_at IS NOT NULL",
        )
        .run(stamp(), id);
      return result.changes === 1;
    },

    listDeletedTogether(id) {
      return db
        .query<{ id: string }, [string]>(
          `SELECT m.id FROM memos m JOIN memos me ON me.id = ?
           WHERE m.deleted_at IS NOT NULL AND me.deleted_at IS NOT NULL AND m.deleted_at = me.deleted_at
             AND (m.id = me.id OR (me.thread_id IS NOT NULL AND m.thread_id = me.thread_id))
           ORDER BY m.seq`,
        )
        .all(id)
        .map((row) => row.id);
    },

    listPurgeable(cutoff) {
      return db
        .query<{ id: string }, [string]>(
          "SELECT id FROM memos WHERE deleted_at IS NOT NULL AND deleted_at <= ? ORDER BY deleted_at, seq",
        )
        .all(cutoff)
        .map((row) => row.id);
    },

    listExpired(cutoff, graceCutoff) {
      return db
        .query<{ id: string }, [string, string]>(
          `SELECT memos.id FROM memos
           WHERE memos.deleted_at IS NULL
             AND memos.state IN ('receiving', 'notified', 'failed', 'needs_route')
             AND NOT ${ANY_FAVORITE_OF_THREAD}
             AND NOT ${ANY_TOPIC_OF_THREAD}
             AND (${LEFT_TOPIC_AT} IS NULL OR ${LEFT_TOPIC_AT} <= ?)
             AND COALESCE((SELECT max(n.created_at) FROM memos n WHERE n.thread_id = memos.thread_id AND n.deleted_at IS NULL),
                          memos.created_at) <= ?
           ORDER BY memos.created_at, memos.seq`,
        )
        .all(graceCutoff, cutoff)
        .map((row) => row.id);
    },

    purge(id) {
      const purged = purge(id);
      const staged = stagedAssets.get(id);
      if (purged && staged) {
        stagedAssets.delete(id);
        staged.onSettled("discarded");
      }
      return purged;
    },

    stageReplyAssets(id, staged) {
      if (!db.query("SELECT 1 FROM memos WHERE id = ?").get(id)) return false;
      const older = stagedAssets.get(id);
      stagedAssets.set(id, staged);
      // Its caller is done with it: the newer staging owns the memo's next commit.
      if (older) older.onSettled("discarded");
      return true;
    },

    attachReplyAssets(params) {
      return attachReplyAssets(params);
    },

    listReplyAssetCandidates({ beforeSeq, limit }) {
      return db
        .query<{ id: string; seq: number; reply_text: string }, [number, number]>(
          `SELECT id, seq, reply_text FROM memos
           WHERE deleted_at IS NULL AND reply_text LIKE '%mermaid%' AND seq < ?
             AND reply_assets_failed = 0
             AND NOT EXISTS (SELECT 1 FROM reply_assets a WHERE a.memo_id = memos.id)
           ORDER BY seq DESC LIMIT ?`,
        )
        .all(beforeSeq ?? Number.MAX_SAFE_INTEGER, limit)
        .map((row) => ({ id: row.id, seq: row.seq, replyText: row.reply_text }));
    },

    markReplyAssetsFailed({ id, replyText }) {
      const result = db
        .query("UPDATE memos SET reply_assets_failed = 1 WHERE id = ? AND reply_text = ?")
        .run(id, replyText);
      return result.changes === 1;
    },

    getReplyAsset(id, assetId) {
      const row = db
        .query<ReplyAssetRow, [string, string]>(
          "SELECT id, block_index, format, scheme, width, height FROM reply_assets WHERE memo_id = ? AND id = ?",
        )
        .get(id, assetId);
      return row ? toReplyAsset(row) : null;
    },

    getReplyArtifact(id, assetId) {
      const row = db
        .query<ReplyArtifactRow, [string, string]>(
          "SELECT id, kind, artifact_index, title, format, bytes FROM reply_artifacts WHERE memo_id = ? AND id = ?",
        )
        .get(id, assetId);
      return row ? toReplyArtifact(row) : null;
    },

    listNonTerminal() {
      return db
        .query<MemoRow, []>(
          `SELECT ${MEMO_SELECT} FROM memos
           WHERE state NOT IN ('receiving', 'notified', 'failed', 'needs_route') ORDER BY seq`,
        )
        .all()
        .map(toMemo);
    },
  };

  return {
    ...memoStore,
    ...createSqliteThreadStore({
      db,
      memosOfThread: (threadId) =>
        db
          .query<MemoRow, [string]>(
            `SELECT ${MEMO_SELECT} FROM memos WHERE thread_id = ? AND deleted_at IS NULL ORDER BY seq`,
          )
          .all(threadId)
          .map(toMemo),
    }),
  };
}
