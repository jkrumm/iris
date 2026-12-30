import { createHash } from "node:crypto";
import type { AudioStore } from "../ports/audio.js";
import type { Clock } from "../ports/clock.js";
import type { Destination } from "../ports/destination.js";
import { log } from "../telemetry/log.js";
import { MemoError } from "./errors.js";
import { memoEvent, type MemoEvents, type MemoListener } from "./events.js";
import {
  continuedThread,
  isDeletable,
  isResultReady,
  isTyped,
  MAX_MEMO_IMAGES,
  MEMO_MODES,
  normalizeKind,
  runsAct,
  stepsFrom,
  type ArtifactListItem,
  type Conversation,
  type Memo,
  type MemoFlags,
  type MemoImage,
  type MemoMode,
  type Receiver,
  type MemoState,
  type Step,
  type StepRecord,
  type Thread,
  type ThreadMessage,
  picturesOnlyText,
  purgeAt,
  mergeByTime,
  threadMessages,
  threadTitle,
} from "./memo.js";
import type { Presets } from "./presets.js";
import type { ReplyAsks } from "./reply-asks.js";
import type { Runner } from "./runner.js";
import type { MemoStore } from "./store.js";

export interface MemoDetail {
  memo: Memo;
  steps: StepRecord[];
  /** Declared by `complete`; until then, the number of segments received so far. */
  segmentCount: number;
}

export interface ThreadDetail {
  thread: Thread;
  /** The memos that ran in the thread, oldest first. */
  memos: Memo[];
  /** The conversation built from those memos' transcripts and replies. */
  messages: ThreadMessage[];
}

/** The `to` of a request: `"hermes"` says what naming none says, and replaces an earlier receiver at `complete`. */
export type RequestedReceiver = "hermes" | Receiver;

export interface MemoService {
  /** The per-segment byte cap; the HTTP layer enforces it while streaming the body in. */
  readonly maxSegmentBytes: number;
  createMemo(params: {
    id: string;
    mode: MemoMode;
    device: string;
    startedAt: string;
    /** Continues this thread (404 when unknown): the memo is delivered into its Hermes session. */
    threadId?: string | undefined;
    /** The preset the client picked (`memo/presets.ts`): an unknown id is the default; none is the conversation's last (newest live memo, else the thread's), else the default. */
    preset?: string | undefined;
    /**
     * Who the memo is for: a factory chat instead of Hermes, whatever the mode (`unavailable` without the factory's
     * chats). The last one named wins until `complete`; none is Hermes.
     */
    to?: RequestedReceiver | undefined;
  }): {
    memo: Memo;
    created: boolean;
  };
  /**
   * A memo typed instead of spoken: created in `transcribed` with `transcript = text` and driven from
   * `act` (`notify` in mode `transcribe`). Idempotent by id: the same body returns the memo, any other body (or device) is a conflict.
   * `images` are pictures the caller has resolved (`Images.attach`): Hermes modes only (`bad_request` in `transcribe`). With no text they
   * are the whole memo, whose text is then the fixed line of `language` (`picturesOnlyText`).
   */
  createTextMemo(params: {
    id: string;
    mode: MemoMode;
    device: string;
    startedAt: string;
    text: string;
    threadId?: string | undefined;
    preset?: string | undefined;
    /** As for `createMemo`. */
    images?: MemoImage[] | undefined;
    language?: string | undefined;
    /** As for `createMemo`; a receiver takes no pictures. */
    to?: RequestedReceiver | undefined;
  }): { memo: Memo; created: boolean };
  putSegment(params: { id: string; index: number; bytes: Uint8Array }): Promise<void>;
  /**
   * `preset` replaces the memo's while it is still `receiving`: the last value wins; a replay of a completed memo changes nothing. The
   * same goes for `images`, resolved by the caller (`Images.attach`), which only a Hermes mode takes (`bad_request` otherwise).
   */
  complete(params: {
    id: string;
    segmentCount: number;
    preset?: string | undefined;
    images?: MemoImage[] | undefined;
    /** As for `createMemo`; absent keeps the memo's. */
    to?: RequestedReceiver | undefined;
  }): Memo;
  retry(params: { id: string; from: Step }): Memo;
  /**
   * Stops the running turn of a memo: `not_running` when there is none to stop, `unavailable` when Hermes cannot be told.
   * The memo goes on to `done` with the text streamed so far.
   */
  stop(id: string): Promise<Memo>;
  /**
   * Sets the given flags (at least one). `bad_state` on a soft-deleted memo. Publishes a flag-change `memo.updated`
   * (`flagChange`: the pipeline did not move, so no `memo.done`, alert or Live Activity push goes with it).
   */
  setFlags(params: { id: string; thread?: boolean | undefined } & MemoFlags): Memo;
  /**
   * Soft delete: the memo stays readable and restorable until `purgeAt`, then the purger removes it. Only settled
   * memos (`notified`, `failed`, and an old `needs_route`) and a memo still `receiving` (a cancelled take; its segments and
   * `complete` are refused with `bad_state` from then on) can be deleted, else `bad_state`. Repeatable: a second call returns
   * the memo with its first `deletedAt` and publishes nothing. `thread` deletes every live memo of the memo's thread at one instant (all
   * or none: `bad_state` while one of them is not settled) and answers with the memo asked for.
   */
  delete(id: string, options?: { thread?: boolean }): Memo;
  /** Undo of `delete`: `bad_state` when the memo is not deleted, `not_found` once its undo window is over (purged or about to be). */
  restore(id: string, options?: { thread?: boolean }): Memo;
  get(id: string): MemoDetail;
  /** `kind` is the memo kind as the client typed it; it is normalised like the stored one (an empty result for text with nothing left). */
  list(params: {
    limit?: number;
    cursor?: string | null | undefined;
    q?: string | undefined;
    kind?: string | undefined;
    state?: MemoState | undefined;
    favorite?: boolean | undefined;
    archived?: boolean | undefined;
    thread?: boolean | undefined;
    /** One row per conversation (see `MemoStore.listMemos`); `conversations` then says which listed memos stand for one, by memo id. */
    collapse?: boolean | undefined;
    /** `only` keeps the transcript-only memos, `exclude` all others. */
    transcripts?: "only" | "exclude" | undefined;
  }): {
    memos: Memo[];
    nextCursor: string | null;
    conversations: Map<string, Conversation>;
  };
  /** Every reply artifact of the live memos, newest memo first; the same limit and cursor rules as `list`. */
  listArtifacts(params: {
    limit?: number;
    cursor?: string | null | undefined;
    q?: string | undefined;
  }): {
    artifacts: ArtifactListItem[];
    nextCursor: string | null;
  };
  /** Newest `updated_at` first; the same limit and cursor rules as `list`. */
  listThreads(params: { limit?: number; cursor?: string | null | undefined }): {
    threads: Thread[];
    nextCursor: string | null;
  };
  /** The thread, its memos and the conversation they make up (Iris's own record, no downstream read); 404 when unknown. */
  getThread(id: string): ThreadDetail;
  /** `ready: false` means the wait timed out or was aborted; `memo` is then the current state. */
  waitForResult(params: {
    id: string;
    waitSeconds: number;
    signal?: AbortSignal;
  }): Promise<{ memo: Memo; ready: boolean }>;
  subscribe(listener: MemoListener): () => void;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_SEGMENTS = 1_000_000; // matches the six-digit file names of the audio store
/** The limit on a typed memo's trimmed text, in Unicode code points. */
const MAX_TEXT_CHARS = 20_000;
const DEFAULT_LIMIT = 20;
const MAX_LIMIT = 100;

function assertSegment(params: { index: number; bytes: Uint8Array; maxBytes: number }) {
  const { index, bytes, maxBytes } = params;
  if (!Number.isInteger(index) || index < 0 || index >= MAX_SEGMENTS) {
    throw new MemoError("bad_request", "segment index out of range");
  }
  if (bytes.byteLength === 0) throw new MemoError("bad_request", "empty segment");
  if (bytes.byteLength > maxBytes) {
    throw new MemoError("too_large", `segment exceeds ${maxBytes} bytes`, { maxBytes });
  }
}

function assertSameSegment(params: {
  id: string;
  index: number;
  stored: string | undefined;
  sha256: string;
}) {
  const { id, index, stored, sha256 } = params;
  if (stored === sha256) return;
  throw new MemoError("conflict", `segment ${index} of ${id} already holds other bytes`);
}

/** A requested receiver as a memo stores it: `"hermes"` is none. */
const receiverOf = (to: RequestedReceiver | undefined): Receiver | null =>
  to === undefined || to === "hermes" ? null : to;

const sameImages = (stored: readonly MemoImage[], given: readonly MemoImage[]) =>
  stored.length === given.length && stored.every((image, i) => image.id === given[i]?.id);

/** A soft-deleted memo takes no change: restore it first. */
function assertLive(memo: Memo) {
  if (memo.deletedAt !== null) throw new MemoError("bad_state", `memo ${memo.id} is deleted`);
}

/** A replay must name the thread the memo was created in (or none, for a memo that continues none). */
function assertSameThread(memo: Memo, threadId: string | undefined) {
  if (continuedThread(memo) === (threadId ?? null)) return;
  throw new MemoError("conflict", `memo ${memo.id} already exists with another thread`);
}

export function createMemoService(deps: {
  store: MemoStore;
  runner: Runner;
  events: MemoEvents;
  audio: AudioStore;
  clock: Clock;
  maxSegmentBytes: number;
  /** Hermes is registered: a thread can only be continued then. Default: no. */
  hermes?: boolean | undefined;
  /** The factory's chats are registered: a memo can only name one as its receiver then. Default: no. */
  chats?: boolean | undefined;
  /** Stops the turn Hermes runs for a memo; absent, nothing ever runs. */
  stopTurn?: Destination["stop"] | undefined;
  /** The asks of replies follow the memos of their conversation: a new turn, a retry and a delete reach them. */
  replyAsks?: Pick<ReplyAsks, "onTurn" | "drop" | "withdraw"> | undefined;
  /** The configured model presets; absent, a memo carries none and Hermes is asked for no model. */
  presets?: Presets | undefined;
  /** A conversation's call speech as thread messages, which `getThread` places among the turns by time; absent, there are none. */
  callMessages?: ((threadId: string) => ThreadMessage[]) | undefined;
}): MemoService {
  const {
    store,
    runner,
    events,
    audio,
    clock,
    maxSegmentBytes,
    hermes = false,
    chats = false,
    replyAsks,
    presets,
    callMessages,
  } = deps;

  /**
   * The preset id a memo is stored with. A named preset that is not configured is the default (logged); none named is the preset
   * the conversation last asked for (its newest live memo's, which counts a turn still queued or running; else the thread's, which
   * only moves when a turn completes), so a conversation keeps its preset, else the default. Null without presets and for a memo that never
   * reaches Hermes.
   */
  const presetFor = (params: {
    id: string;
    mode: MemoMode;
    to: Receiver | null;
    requested: string | undefined;
    threadId?: string | undefined;
  }): string | null => {
    const { id, mode, to, requested, threadId } = params;
    if (!presets || to || !runsAct(mode, to)) return null;
    if (requested !== undefined) {
      const { preset, fellBack } = presets.resolve(requested);
      if (fellBack) log("memo.preset_unknown", { memo_id: id, preset: requested });
      return preset.id;
    }
    const inherited =
      threadId === undefined
        ? undefined
        : (store
            .listThreadMemos(threadId)
            .findLast((turn) => turn.from === null && turn.to === null)?.preset ??
          store.getThread(threadId)?.preset);
    return presets.resolve(inherited).preset.id;
  };

  const writing = new Map<string, Promise<unknown>>();
  const serialized = async (key: string, work: () => Promise<void>) => {
    const run = (writing.get(key) ?? Promise.resolve()).catch(() => undefined).then(work);
    writing.set(key, run);
    try {
      await run;
    } finally {
      if (writing.get(key) === run) writing.delete(key);
    }
  };

  /**
   * The first part of a transcript becomes its thread when a continuation names it (id = the memo's id): only a live,
   * unpromoted `transcribe` memo that has its text qualifies, anything else is no thread.
   */
  const promoteTranscript = (memoId: string): Thread | null => {
    const first = store.getMemo(memoId);
    if (
      !first ||
      first.deletedAt !== null ||
      first.mode !== "transcribe" ||
      first.to !== null ||
      first.threadId !== null
    ) {
      return null;
    }
    if (first.transcript === null || first.transcript.trim() === "") {
      throw new MemoError(
        "bad_state",
        `memo ${memoId} has no transcript yet, so it cannot be continued`,
      );
    }
    store.startTranscriptThread({
      id: memoId,
      title: first.summary?.headline ?? threadTitle(first.transcript),
    });
    return store.getThread(memoId);
  };

  /** The receiver can be delivered to and takes what the memo carries. */
  const assertReceiver = (params: { to: Receiver | null; images: readonly MemoImage[] }) => {
    const { to, images } = params;
    if (!to) return;
    if (!chats) {
      throw new MemoError(
        "unavailable",
        "the factory is not available, so a memo cannot go to a chat",
      );
    }
    if (images.length > 0) {
      throw new MemoError("bad_request", "a memo for a factory chat takes no images");
    }
  };

  const assertThreadFits = (params: { thread: Thread; mode: MemoMode; to: Receiver | null }) => {
    const { thread, mode, to } = params;
    const transcript = thread.kind === "transcript";
    if (transcript === runsAct(mode, to)) {
      throw new MemoError(
        "conflict",
        `thread ${thread.id} is a ${transcript ? "transcript" : "hermes"} thread, which mode ${mode} cannot continue`,
      );
    }
    if (!transcript && !to && !hermes) {
      throw new MemoError(
        "destination_unavailable",
        "hermes is not available, so a thread cannot be continued",
      );
    }
  };

  /**
   * A thread to continue must exist and be of the memo's kind: a `transcribe` memo continues a transcript (its first memo's id
   * names it), every other mode a Hermes session, which needs Hermes registered (a turn accepted now could only fail at act).
   * A replay of an existing memo is judged by its stored thread instead (`assertSameThread`).
   */
  const assertCanContinue = (params: {
    id: string;
    mode: MemoMode;
    to: Receiver | null;
    threadId: string | undefined;
  }) => {
    const { id, mode, to, threadId } = params;
    if (threadId === undefined || store.getMemo(id)) return;
    const thread =
      store.getThread(threadId) ?? (runsAct(mode, to) ? null : promoteTranscript(threadId));
    if (!thread) throw new MemoError("not_found", `thread ${threadId} not found`);
    assertThreadFits({ thread, mode, to });
  };

  /** A receiver named for a memo still being recorded: it can go there and, continuing a conversation, still fits it. */
  const assertNewReceiver = (memo: Memo, to: Receiver | null) => {
    assertReceiver({ to, images: [] });
    const thread = memo.threadId === null ? null : store.getThread(memo.threadId);
    if (thread) assertThreadFits({ thread, mode: memo.mode, to });
  };

  /** The ids of the live memos of the memo's thread, oldest first; the memo alone when it has no thread. */
  const liveIdsOfThread = (memo: Memo): string[] =>
    memo.threadId === null ? [memo.id] : store.listThreadMemos(memo.threadId).map((m) => m.id);

  const publishFlagChange = (memo: Memo) =>
    events.publish(memoEvent({ memo, step: null, clock, flagChange: true }));

  const drive = (id: string) =>
    runner
      .drive(id)
      .catch((err: unknown) => log("memo.drive_failed", { memo_id: id, error: String(err) }));

  const mustGet = (id: string) => {
    const memo = store.getMemo(id);
    if (!memo) throw new MemoError("not_found", `memo ${id} not found`);
    return memo;
  };

  return {
    maxSegmentBytes,

    createMemo({ id, mode, device, startedAt, threadId, preset, to }) {
      if (!UUID.test(id)) throw new MemoError("bad_request", "id must be a UUID");
      if (!MEMO_MODES.includes(mode)) throw new MemoError("bad_request", `unknown mode ${mode}`);
      if (Number.isNaN(Date.parse(startedAt))) {
        throw new MemoError("bad_request", "startedAt must be an ISO timestamp");
      }
      const receiver = receiverOf(to);
      assertReceiver({ to: receiver, images: [] });
      assertCanContinue({ id, mode, to: receiver, threadId });
      const result = store.createMemo({
        id,
        mode,
        device,
        startedAt,
        threadId,
        preset: presetFor({ id, mode, to: receiver, requested: preset, threadId }),
        to: receiver,
      });
      if (!result.created) {
        if (result.memo.device !== device) {
          throw new MemoError("conflict", `memo ${id} belongs to another device`);
        }
        assertSameThread(result.memo, threadId);
        // The last receiver named wins until `complete`; a replay that names none keeps the stored one.
        if (to === undefined || result.memo.state !== "receiving") return result;
        assertNewReceiver(result.memo, receiver);
        store.setReceiver({ id, to: receiver });
        return { memo: mustGet(id), created: false };
      }
      const { memo } = result;
      events.publish(memoEvent({ memo, step: null, clock }));
      return { memo, created: true };
    },

    createTextMemo(params) {
      const { id, mode, device, startedAt, text, threadId, preset, language } = params;
      const images = params.images ?? [];
      const to = receiverOf(params.to);
      if (!UUID.test(id)) throw new MemoError("bad_request", "id must be a UUID");
      if (!MEMO_MODES.includes(mode)) throw new MemoError("bad_request", `unknown mode ${mode}`);
      if (Number.isNaN(Date.parse(startedAt))) {
        throw new MemoError("bad_request", "startedAt must be an ISO timestamp");
      }
      assertReceiver({ to, images });
      if (images.length > 0 && !runsAct(mode, to)) {
        throw new MemoError("bad_request", `mode ${mode} takes no images`);
      }
      if (images.length > MAX_MEMO_IMAGES) {
        throw new MemoError("bad_request", `at most ${MAX_MEMO_IMAGES} images`);
      }
      const typed = text.trim();
      const trimmed = typed === "" && images.length > 0 ? picturesOnlyText(language) : typed;
      if (trimmed === "") throw new MemoError("bad_request", "text must not be empty");
      // the limit counts code points, not UTF-16 units
      // oxlint-disable-next-line typescript/no-misused-spread
      if ([...trimmed].length > MAX_TEXT_CHARS) {
        throw new MemoError("bad_request", `text exceeds ${MAX_TEXT_CHARS} characters`);
      }
      assertCanContinue({ id, mode, to, threadId });
      const result = store.createTextMemo({
        id,
        mode,
        device,
        startedAt,
        text: trimmed,
        threadId,
        preset: presetFor({ id, mode, to, requested: preset, threadId }),
        images,
        to,
      });
      if (!result.created) {
        const { memo } = result;
        if (memo.device !== device) {
          throw new MemoError("conflict", `memo ${id} belongs to another device`);
        }
        const same =
          isTyped(memo) &&
          memo.mode === mode &&
          memo.startedAt === startedAt &&
          memo.transcript === trimmed &&
          sameImages(memo.images, images) &&
          JSON.stringify(memo.to) === JSON.stringify(to) &&
          continuedThread(memo) === (threadId ?? null);
        if (!same) throw new MemoError("conflict", `memo ${id} already exists with another body`);
        return result;
      }
      const { memo } = result;
      events.publish(memoEvent({ memo, step: null, clock }));
      // A message to a factory chat answers no question Hermes asked.
      if (threadId !== undefined && !to) replyAsks?.onTurn({ threadId, memoId: id });
      void drive(id);
      return { memo, created: true };
    },

    async putSegment({ id, index, bytes }) {
      const memo = mustGet(id);
      if (memo.state !== "receiving") {
        throw new MemoError("bad_state", `memo ${id} is ${memo.state}, no longer receiving`);
      }
      assertLive(memo);
      assertSegment({ index, bytes, maxBytes: maxSegmentBytes });
      const sha256 = createHash("sha256").update(bytes).digest("hex");
      // Uploads of one (memo, index) run one at a time, so a conflicting upload can never
      // replace the file a stored sha256 describes.
      await serialized(`${id}/${index}`, async () => {
        const existing = store.getSegment({ id, index });
        if (existing) return assertSameSegment({ id, index, stored: existing.sha256, sha256 });
        await audio.put({ id, index, bytes });
        // `complete` or `delete` may have run while the write was in flight; the check and the insert below
        // are synchronous, so no row can land after the memo left `receiving` or was deleted.
        try {
          const current = mustGet(id);
          if (current.state !== "receiving") {
            throw new MemoError("bad_state", `memo ${id} is no longer receiving`);
          }
          assertLive(current);
          store.recordSegment({ id, index, bytes: bytes.byteLength, sha256 });
        } catch (err) {
          // No row names this file, so nothing the memo (or a restore of it) needs is lost; the purge would only find it later.
          await audio.removeSegment({ id, index }).catch((cleanup: unknown) => {
            log("segment.cleanup_failed", { memo_id: id, index, error: String(cleanup) });
          });
          throw err;
        }
      });
    },

    complete({ id, segmentCount, preset, images = [], to }) {
      if (!Number.isInteger(segmentCount) || segmentCount < 1 || segmentCount > MAX_SEGMENTS) {
        throw new MemoError("bad_request", "segmentCount must be a positive integer");
      }
      const memo = mustGet(id);
      if (memo.state !== "receiving") {
        if (memo.segmentCount === segmentCount) return memo;
        throw new MemoError(
          "conflict",
          `memo ${id} was completed with ${memo.segmentCount} segments`,
        );
      }
      assertLive(memo);
      const receiver = to === undefined ? memo.to : receiverOf(to);
      if (to !== undefined) assertNewReceiver(memo, receiver);
      assertReceiver({ to: receiver, images });
      if (images.length > 0 && !runsAct(memo.mode, receiver)) {
        throw new MemoError("bad_request", `mode ${memo.mode} takes no images`);
      }
      const indices = store.listSegmentIndices(id);
      const extra = indices.filter((i) => i >= segmentCount);
      if (extra.length > 0) {
        throw new MemoError(
          "conflict",
          `memo ${id} holds segments past segmentCount ${segmentCount}: ${extra.join(", ")}`,
        );
      }
      const have = new Set(indices);
      const missing = Array.from({ length: segmentCount }, (_, i) => i).filter((i) => !have.has(i));
      if (missing.length > 0) {
        throw new MemoError("missing_segments", `${missing.length} segments missing`, { missing });
      }
      // A memo that was for a chat carries no preset: back with Hermes it takes the conversation's, as `createMemo` would.
      const picked =
        preset === undefined && (receiver || memo.preset !== null)
          ? null
          : presetFor({
              id,
              mode: memo.mode,
              to: receiver,
              requested: preset,
              threadId: memo.threadId ?? undefined,
            });
      if (!store.markReceived({ id, segmentCount, preset: picked, images, to: receiver })) {
        throw new MemoError("bad_state", `memo ${id} is no longer receiving`);
      }
      const received = mustGet(id);
      // A spoken follow-up is a turn once it is whole: a take thrown away leaves the open question standing.
      if (received.threadId !== null && !received.to)
        replyAsks?.onTurn({ threadId: received.threadId, memoId: id });
      events.publish(memoEvent({ memo: received, step: "ingest", clock }));
      void drive(id);
      return received;
    },

    retry(params) {
      const existing = store.getMemo(params.id);
      if (existing) assertLive(existing);
      // A typed memo has no audio to transcribe again: `transcribe` would clear its only text.
      if (params.from === "transcribe") {
        const memo = store.getMemo(params.id);
        if (memo && isTyped(memo)) {
          throw new MemoError("bad_request", "a typed memo has no recording, retry from act");
        }
      }
      const retried = runner.retry(params);
      // The reply an ask was read from is gone: the ask goes with it and `act` makes a new one if the new reply holds it.
      if (stepsFrom(params.from).includes("act")) replyAsks?.drop(params.id);
      return retried;
    },

    async stop(id) {
      assertLive(mustGet(id));
      const result = await (deps.stopTurn?.(id) ?? Promise.resolve("not_running" as const)).catch(
        (err: unknown) => {
          log("memo.stop_failed", { memo_id: id, error: String(err) });
          throw new MemoError("unavailable", "hermes could not be told to stop");
        },
      );
      if (result === "not_running") {
        throw new MemoError("not_running", `memo ${id} has no running turn`);
      }
      return mustGet(id);
    },

    setFlags({ id, done, favorite, archived, thread }) {
      if (done === undefined && favorite === undefined && archived === undefined) {
        throw new MemoError("bad_request", "set at least one of done, favorite, archived");
      }
      assertLive(mustGet(id));
      const ids = thread ? liveIdsOfThread(mustGet(id)) : [id];
      for (const target of ids) {
        if (!store.setFlags({ id: target, done, favorite, archived })) {
          throw new MemoError("bad_state", `memo ${target} is deleted`);
        }
        publishFlagChange(mustGet(target));
      }
      return mustGet(id);
    },

    delete(id, options) {
      const memo = mustGet(id);
      if (memo.deletedAt !== null) return memo;
      const targets = (options?.thread ? liveIdsOfThread(memo) : [id]).map(mustGet);
      for (const target of targets) {
        if (!isDeletable(target.state)) {
          throw new MemoError(
            "bad_state",
            `memo ${target.id} is ${target.state}, only settled memos can be deleted`,
          );
        }
      }
      const at = clock.now().toISOString();
      for (const target of targets) {
        store.markDeleted({ id: target.id, at });
        replyAsks?.withdraw(target.id);
        publishFlagChange(mustGet(target.id));
      }
      return mustGet(id);
    },

    restore(id, options) {
      const memo = mustGet(id);
      const until = purgeAt(memo);
      if (until === null) throw new MemoError("bad_state", `memo ${id} is not deleted`);
      // Past its window the memo is the sweeper's: the files may be going already.
      if (until <= clock.now().toISOString()) {
        throw new MemoError("not_found", `memo ${id} was purged`);
      }
      // One delete of a conversation took every turn at one instant; its undo brings them all back.
      for (const target of options?.thread ? store.listDeletedTogether(id) : [id]) {
        if (!store.restore(target)) {
          if (target === id) throw new MemoError("bad_state", `memo ${id} is not deleted`);
          continue;
        }
        publishFlagChange(mustGet(target));
      }
      return mustGet(id);
    },

    get(id) {
      const memo = mustGet(id);
      return {
        memo,
        steps: store.listStepRecords(id),
        segmentCount: memo.segmentCount ?? store.listSegmentIndices(id).length,
      };
    },

    list({
      limit = DEFAULT_LIMIT,
      cursor,
      q,
      kind,
      state,
      favorite,
      archived,
      thread,
      collapse,
      transcripts,
    }) {
      // A kind with nothing left after normalising names no memo: the filter still applies, and matches none.
      const wanted = kind === undefined ? undefined : (normalizeKind(kind) ?? "");
      const page = store.listMemos({
        limit: Math.min(Math.max(Math.floor(limit), 1), MAX_LIMIT),
        cursor,
        q,
        kind: wanted,
        state,
        favorite,
        archived,
        thread,
        collapse,
        transcripts,
      });
      const conversations = new Map<string, Conversation>();
      if (collapse) {
        const byThread = store.conversations(
          page.memos.flatMap((memo) => (memo.threadId === null ? [] : [memo.threadId])),
        );
        for (const memo of page.memos) {
          const conversation = memo.threadId === null ? undefined : byThread.get(memo.threadId);
          if (conversation) conversations.set(memo.id, conversation);
        }
      }
      return { ...page, conversations };
    },

    listArtifacts({ limit = DEFAULT_LIMIT, cursor, q }) {
      return store.listArtifacts({
        limit: Math.min(Math.max(Math.floor(limit), 1), MAX_LIMIT),
        cursor,
        q,
      });
    },

    listThreads({ limit = DEFAULT_LIMIT, cursor }) {
      return store.listThreads({
        limit: Math.min(Math.max(Math.floor(limit), 1), MAX_LIMIT),
        cursor,
      });
    },

    getThread(id) {
      const thread = store.getThread(id);
      if (!thread) throw new MemoError("not_found", `thread ${id} not found`);
      const memos = store.listThreadMemos(id);
      const replies = store.listThreadReplies(id);
      const messages = mergeByTime(
        threadMessages(memos.map((memo) => ({ memo, repliedAt: replies.get(memo.id) ?? null }))),
        callMessages?.(id) ?? [],
      );
      return { thread, memos, messages };
    },

    waitForResult({ id, waitSeconds, signal }) {
      const memo = mustGet(id);
      if (isResultReady(memo.state)) return Promise.resolve({ memo, ready: true });
      if (waitSeconds <= 0 || signal?.aborted) return Promise.resolve({ memo, ready: false });

      return new Promise((resolve) => {
        const finish = (ready: boolean) => {
          unsubscribe();
          clearTimeout(timer);
          signal?.removeEventListener("abort", onAbort);
          resolve({ memo: store.getMemo(id) ?? memo, ready });
        };
        const onAbort = () => finish(false);
        const unsubscribe = events.subscribe((event) => {
          if (event.id === id && isResultReady(event.state)) finish(true);
        });
        const timer = setTimeout(() => finish(false), waitSeconds * 1000);
        signal?.addEventListener("abort", onAbort, { once: true });
      });
    },

    subscribe: (listener) => events.subscribe(listener),
  };
}
