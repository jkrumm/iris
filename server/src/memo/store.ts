import type {
  Memo,
  MemoFlags,
  MemoImage,
  MemoMode,
  MemoColumnPatch,
  MemoPatch,
  MemoState,
  ReplyArtifact,
  ArtifactListItem,
  ReplyAsset,
  Step,
  StepRecord,
  Thread,
  Conversation,
  ThreadUpsert,
} from "./memo.js";

/** The read side of threads; the rows are written by `act` (`openThread` when its turn begins, `MemoPatch.thread` with its reply). */
export interface ThreadStore {
  getThread(id: string): Thread | null;
  /**
   * Newest `updated_at` first, ties by id. `nextCursor` is null on the last page; the cursor is the last row's
   * (`updated_at`, id), so it stays valid as threads are added or updated. A malformed cursor is `bad_request`.
   */
  listThreads(params: { limit: number; cursor?: string | null | undefined }): {
    threads: Thread[];
    nextCursor: string | null;
  };
  /** The memos whose `thread_id` is `id`, oldest first. */
  listThreadMemos(id: string): Memo[];
  /** When `act` finished (the assistant's reply landed) for each live memo of the thread that got that far, by memo id. */
  listThreadReplies(id: string): Map<string, string>;
  /**
   * The conversations among `threadIds`, by thread id: only threads with at least two live memos have one (a memo alone in its
   * session is no conversation). The title is the first live memo's summary headline, else the thread's title, else the clipped transcript.
   */
  conversations(threadIds: readonly string[]): Map<string, Conversation>;
}

/** Synchronous on purpose: the one adapter is bun:sqlite, and every method is a single statement or transaction. */
export interface MemoStore extends ThreadStore {
  /**
   * Makes a memo the first part of a `transcript` thread: one transaction inserts the thread (id = the memo's id) and sets the
   * memo's `thread_id` to it. Idempotent: an existing thread stays as it is. False when the memo does not exist.
   */
  startTranscriptThread(params: { id: string; title: string }): boolean;
  /**
   * Opens the thread of a memo that starts its own session, as its turn begins: one transaction writes the thread row and sets
   * the memo's `thread_id`, so a follow-up sent while the turn runs can continue it. False (and nothing written) when the memo
   * already has a thread.
   */
  openThread(params: { memoId: string; thread: ThreadUpsert }): boolean;
  /**
   * Idempotent on `id`: an existing memo is returned untouched with `created: false`. `threadId` names the thread the new
   * memo continues (the service has checked it exists); it is ignored for an existing memo.
   */
  createMemo(params: {
    id: string;
    mode: MemoMode;
    device: string;
    startedAt: string;
    threadId?: string | undefined;
    /** The resolved preset id (`MemoService` checks it); ignored for an existing memo. */
    preset?: string | null | undefined;
  }): {
    memo: Memo;
    created: boolean;
  };
  /**
   * A memo typed instead of spoken: created directly in `transcribed` with `transcript` set, no
   * segments, no ingest or transcribe step. Idempotent on `id` like `createMemo`.
   */
  createTextMemo(params: {
    id: string;
    mode: MemoMode;
    device: string;
    startedAt: string;
    text: string;
    threadId?: string | undefined;
    preset?: string | null | undefined;
    /** The pictures it came with (`MemoService` has resolved them); none when absent. */
    images?: MemoImage[] | undefined;
  }): { memo: Memo; created: boolean };
  getMemo(id: string): Memo | null;
  /**
   * History, newest first. `q` searches the transcript, the summary headline, the reply text, Hermes's headline and the thread title (case,
   * umlaut and prefix insensitive, terms ANDed; a query with no hit is retried with its misspelt words corrected), `kind` (the memo's kind, exact; the caller normalises it) and `state` filter exactly; all
   * combine. Soft-deleted memos never appear; archived ones only with `archived`, which then lists nothing else. `favorite`
   * keeps the favorites, `thread` the memos of a conversation (a thread with at least two live memos: one that was continued; a memo alone in its session is none). `nextCursor` is null on the last page; cursors stay
   * valid as memos are added. `collapse` lists a conversation once, as its newest live memo (whatever the filters say about the
   * other turns): `state`, `kind`, `archived` and the cursor read that memo, `favorite` keeps a conversation with any favorite turn, and `q` finds
   * a conversation by any of its turns. A memo alone in its session is listed as it is.
   */
  listMemos(params: {
    limit: number;
    cursor?: string | null | undefined;
    q?: string | undefined;
    kind?: string | undefined;
    state?: MemoState | undefined;
    favorite?: boolean | undefined;
    archived?: boolean | undefined;
    thread?: boolean | undefined;
    collapse?: boolean | undefined;
    /** Keeps the memos filed in this topic (a thread is filed whole, so a collapsed list sees the same conversations). */
    topic?: string | undefined;
    /** `only` keeps the memos of mode `transcribe`, `exclude` all others (a collapsed list reads the newest memo of a conversation). */
    transcripts?: "only" | "exclude" | undefined;
  }): {
    memos: Memo[];
    nextCursor: string | null;
  };

  /**
   * Every reply artifact of the live memos, archived ones included, newest memo first and then by asset id. `q` is a
   * case-insensitive substring of the artifact's title or of the memo's headline. A malformed cursor is a `bad_request`.
   */
  listArtifacts(params: {
    limit: number;
    cursor?: string | null | undefined;
    q?: string | undefined;
  }): {
    artifacts: ArtifactListItem[];
    nextCursor: string | null;
  };

  /** First write wins: false when the index already has a row, which is left untouched. */
  recordSegment(params: { id: string; index: number; bytes: number; sha256: string }): boolean;
  getSegment(params: { id: string; index: number }): { bytes: number; sha256: string } | null;
  listSegmentIndices(id: string): number[];
  /**
   * Takes in progress: memos still `receiving` (not deleted) whose last segment arrived at or after `since`, or that
   * were created at or after `since` and have no segment yet. An abandoned take falls out once it is older than that.
   */
  countActiveTakes(since: string): number;

  /**
   * receiving → received compare-and-set; false when the memo is not `receiving` or is soft-deleted. A `preset` replaces the memo's
   * (the last value wins until here); absent or null keeps it.
   */
  markReceived(params: {
    id: string;
    segmentCount: number;
    preset?: string | null | undefined;
    /** Replaces the memo's pictures while it is still `receiving`; absent keeps them. */
    images?: MemoImage[] | undefined;
  }): boolean;
  /** The id of every picture a memo names, deleted memos not yet purged included, repeats and all: what keeps the stored copies alive. */
  listImageIds(): string[];

  /** Replaces any earlier row for the step, so a re-run starts a clean timeline entry. */
  markStepStarted(params: { id: string; step: Step }): void;
  /**
   * A transient failure the runner will retry: counts the next try on the running step row and records the failure as its
   * `error` (cleared again when a try succeeds). Returns the new attempt number, null when the step is not running.
   */
  markStepRetrying(params: { id: string; step: Step; error: string }): number | null;
  /**
   * Atomic step completion: compare-and-set `from` → `to` first; only when it won, marks the step
   * done and applies `patch`, all in one transaction. False (nothing written) when the memo is no
   * longer in `from`.
   */
  completeStep(params: {
    id: string;
    step: Step;
    from: MemoState;
    to: MemoState;
    usage?: unknown;
    costUsd?: number | undefined;
    patch?: MemoPatch | undefined;
  }): boolean;
  /**
   * Writes what a step's late work produced (`StepResult.late`): the patch's columns, and the step row's usage and cost
   * when given. Only while the step's row is still the `done` one that started at `startedAt`, so a re-run of the step
   * (or a retry from an earlier one) is never overwritten by the run before it. False (nothing written) otherwise.
   */
  completeLate(params: {
    id: string;
    step: Step;
    startedAt: string;
    usage?: unknown;
    costUsd?: number | undefined;
    patch: MemoColumnPatch;
  }): boolean;
  /**
   * Late work of a step failed for good: the step's row turns `failed` with `error` (the memo's state stays, a `notified`
   * memo is then one `POST /retry` from the step can reset). Same guard as `completeLate`.
   */
  failLate(params: { id: string; step: Step; startedAt: string; error: string }): boolean;
  /** Also moves the memo to `failed` and records `failedStep` and `error`, compare-and-set from `from`; false (nothing written) when the memo left `from`. */
  markStepFailed(params: { id: string; step: Step; from: MemoState; error: string }): boolean;
  /**
   * An optional step failed for good: records the failure on its step row (error and attempts stay) and moves the memo
   * on to the state the step would have reached, compare-and-set from `from`, without marking the memo failed. False
   * (nothing written, the step row stays as it was) when the memo left `from`. Throws for a step that is not optional.
   */
  skipStep(params: { id: string; step: Step; from: MemoState; error: string }): boolean;
  /**
   * failed → stateBefore(from), clearing error, failedStep, the timeline and the data columns of `from` and later steps (steps an
   * old memo had and the pipeline no longer has included); false if not failed. Also resets a `notified` memo when `from` is an
   * optional step whose row is `failed` (the memo ended without its result).
   */
  resetForRetry(params: { id: string; from: Step }): boolean;
  listStepRecords(id: string): StepRecord[];
  /** Sets the given flags of a live memo (`archived` stamps or clears `archived_at`); false when the memo is unknown or soft-deleted. */
  setFlags(params: { id: string } & MemoFlags): boolean;
  /** Soft-deletes at `at`; a memo that is already deleted keeps its `deleted_at`. False when unknown. */
  markDeleted(params: { id: string; at: string }): boolean;
  /** Clears `deleted_at`; false when the memo is unknown or not deleted. */
  restore(id: string): boolean;
  /** The soft-deleted memos of the memo's thread that were deleted at the same instant as it (the memo included): one delete of a conversation. Just the memo when it has no thread. */
  listDeletedTogether(id: string): string[];
  /** Ids of the memos soft-deleted at or before `cutoff` (ISO), oldest deletion first. */
  listPurgeable(cutoff: string): string[];
  /**
   * Ids of the live memos past retention, oldest first: in a state `isDeletable` allows, not a favorite, with no live favorite in
   * their thread, in no topic (nor any live memo of their thread), and whose conversation is old: the newest `created_at` of the thread's
   * live memos (the memo's own without a thread) is at or before `cutoff` (ISO). A conversation that left a topic (its newest
   * `topic_left_at`) stays until that is at or before `graceCutoff` (ISO) too.
   */
  listExpired(cutoff: string, graceCutoff: string): string[];
  /**
   * Removes a soft-deleted memo with its steps, segments, old routing decisions, reply assets and tokens (the search index follows by trigger).
   * A thread whose `last_memo_id` was the memo points at its newest remaining memo; a thread left with no memos is
   * deleted. False when the memo is unknown or not deleted.
   */
  purge(id: string): boolean;

  /**
   * Stages the assets rendered for a reply that `completeStep` has not committed yet (the `act` handler renders before its
   * patch lands). Nothing is visible, no row is written, until `completeStep` commits a patch whose `replyText` is
   * `staged.replyText`: that transaction replaces the memo's rows with the staged ones (and sets or clears the failed
   * marker) and `onSettled("committed")` follows. A patch that loses its compare-and-set changes nothing, so the rows
   * of an earlier committed reply stay, and `onSettled("discarded")` follows (the new files are the caller's to remove).
   * A winning patch with any other reply text drops the rows (they describe a reply that is gone). Only the latest
   * staging of a memo is tracked, in memory: a newer one settles the older as discarded. `resetForRetry` from `act`
   * discards it too, `purge` discards it too. A restart re-runs the step. False when the memo is unknown (nothing staged).
   */
  stageReplyAssets(id: string, staged: StagedReplyAssets): boolean;
  /**
   * Stores assets for a reply that is already committed (the backfill): only when the memo is live, its `reply_text` is
   * still `replyText` and it has no assets yet. False otherwise; the caller removes its files.
   */
  attachReplyAssets(params: {
    id: string;
    replyText: string;
    assets: readonly ReplyAsset[];
  }): boolean;
  /**
   * Live memos whose `reply_text` mentions mermaid, that have no reply asset rows and are not marked failed, newest first
   * (`seq` below `beforeSeq`). The caller decides whether a reply really contains a fence.
   */
  listReplyAssetCandidates(params: {
    beforeSeq?: number | undefined;
    limit: number;
  }): { id: string; seq: number; replyText: string }[];
  /**
   * Marks the memo's committed reply as one whose diagrams all failed to render, so `listReplyAssetCandidates` skips it.
   * Only while `reply_text` is still `replyText`; a changed reply (a winning `completeStep` with a reply, `resetForRetry`
   * from `act`) clears it. False when the memo is unknown or its reply changed.
   */
  markReplyAssetsFailed(params: { id: string; replyText: string }): boolean;
  /** One asset of the memo, whatever its state (the media route checks deletion itself); null when unknown. */
  getReplyAsset(id: string, assetId: string): ReplyAsset | null;
  /** One artifact of the memo, whatever its state; null when unknown. */
  getReplyArtifact(id: string, assetId: string): ReplyArtifact | null;

  /** Memos the runner must resume after a restart: not receiving, notified, failed or (an old row) needs_route. */
  listNonTerminal(): Memo[];
}

/** Reply assets rendered before their reply is committed; see `MemoStore.stageReplyAssets`. */
export interface StagedReplyAssets {
  replyText: string;
  assets: readonly ReplyAsset[];
  /** The reply's artifacts, committed and replaced exactly like `assets`. */
  artifacts: readonly ReplyArtifact[];
  /** The reply has Mermaid fences and not one rendered: stored as the failed marker with the commit. */
  failed: boolean;
  /** Called once, after the transaction, when the reply is settled. Must not throw. */
  onSettled: (outcome: "committed" | "discarded") => void;
}
