import type { ToolStep } from "./step-label.js";

export const MEMO_MODES = ["auto", "journal", "hermes", "tab", "chat", "transcribe"] as const;
export type MemoMode = (typeof MEMO_MODES)[number];

/** The `triage` route of a memo that never reached Hermes: the host puts it in the prompt as the memo's destination. */
export const TRANSCRIBE_ROUTE = "transcript only, not sent to an assistant";
/** The same for a memo with a receiver. */
export const CHAT_ROUTE = "sent to a chat of the software factory";

/** A receiver a memo names instead of Hermes: a chat of the software factory, or a new chat of a product. */
export type Receiver = { chat: number } | { product: string };

/**
 * A memo with a receiver is delivered to the factory (`act`) whatever its mode. Without one, every mode but `transcribe` hands the
 * memo to Hermes, and `transcribe` stops after the transcript. The other modes are the owner's pick as the app offered it (`auto`
 * and `hermes` pick nothing); Hermes decides either way.
 */
export const runsAct = (mode: MemoMode, to: Receiver | null): boolean =>
  to !== null || mode !== "transcribe";

export const MEMO_STATES = [
  "receiving",
  "received",
  "transcribed",
  "routed",
  "needs_route",
  "acted",
  "summarized",
  "notified",
  "failed",
] as const;
export type MemoState = (typeof MEMO_STATES)[number];

/** Every step a row of the timeline can name: `route` only on memos from before Hermes decided. */
export const STEPS = ["ingest", "transcribe", "route", "act", "summarize", "notify"] as const;
export type Step = (typeof STEPS)[number];
/** Steps a handler implements; `ingest` is driven by the upload `complete` call. */
export type HandlerStep = "transcribe" | "act" | "summarize" | "notify";

/** The triage result (agw `triage`, step `summarize`): a notification headline, a longer detail line and 1–2 spoken sentences. */
export interface Summary {
  headline: string;
  detail: string;
  spoken: string;
}

const ASSET_SCHEMES = ["light", "dark"] as const;
export type AssetScheme = (typeof ASSET_SCHEMES)[number];
const ASSET_FORMATS = ["svg", "png"] as const;
export type AssetFormat = (typeof ASSET_FORMATS)[number];

/** One stored file of a rendered reply block; `id` names the file under the memo (`GET /memos/:id/assets/:assetId`). */
export interface ReplyAsset {
  id: string;
  /** Zero-based position among the reply's ```mermaid fences, in document order. */
  block: number;
  format: AssetFormat;
  scheme: AssetScheme;
  /** The diagram's size in points (the PNG is a multiple of it). */
  width: number;
  height: number;
}

/** A Mermaid block of the reply with all four renderings: the asset ids by format and colour scheme. */
export interface ReplyBlock {
  index: number;
  kind: "mermaid";
  width: number;
  height: number;
  svg: Record<AssetScheme, string>;
  png: Record<AssetScheme, string>;
}

/** Groups stored assets into blocks, ordered by index; a block missing one of its four renderings is dropped. */
export function groupReplyBlocks(assets: readonly ReplyAsset[]): ReplyBlock[] {
  const byBlock = new Map<number, ReplyAsset[]>();
  for (const asset of assets)
    byBlock.set(asset.block, [...(byBlock.get(asset.block) ?? []), asset]);
  const blocks: ReplyBlock[] = [];
  for (const [index, files] of [...byBlock].toSorted(([a], [b]) => a - b)) {
    const idOf = (format: AssetFormat, scheme: AssetScheme) =>
      files.find((f) => f.format === format && f.scheme === scheme)?.id;
    const [svgLight, svgDark, pngLight, pngDark] = [
      idOf("svg", "light"),
      idOf("svg", "dark"),
      idOf("png", "light"),
      idOf("png", "dark"),
    ];
    const first = files[0];
    if (!first || !svgLight || !svgDark || !pngLight || !pngDark) continue;
    blocks.push({
      index,
      kind: "mermaid",
      width: first.width,
      height: first.height,
      svg: { light: svgLight, dark: svgDark },
      png: { light: pngLight, dark: pngDark },
    });
  }
  return blocks;
}

/**
 * A typed artifact of the reply: an `iris-show` spec or an `iris-doc` document, stored as one file (`GET /memos/:id/assets/:assetId`).
 * A doc with no format is a factory card: the title of an `artifact=<id>` fence, with no file.
 */
export interface ReplyArtifact {
  /** The asset id of the file. */
  id: string;
  /** Zero-based position among the reply's fences of the same kind, in document order, counting invalid ones. */
  index: number;
  kind: "show" | "doc";
  title: string | null;
  /** Documents only; null for a show spec and for a factory card. */
  format: "markdown" | "html" | null;
  /** Size of the stored file; 0 for a factory card. */
  bytes: number;
}

/** A reply artifact of a live memo, as the artifact list shows it (`GET /artifacts`). */
export interface ArtifactListItem {
  memoId: string;
  threadId: string | null;
  /** The asset id of the file: `GET /memos/:id/assets/:assetId` serves it. */
  assetId: string;
  kind: "show" | "doc";
  format: "markdown" | "html" | null;
  /** The artifact's own title, else the memo's headline; null when neither. */
  title: string | null;
  /** The title of the memo's conversation (its thread); null for a memo with no thread or an untitled one. */
  threadTitle: string | null;
  /** The memo's creation time. */
  createdAt: string;
  /** The memo's own favorite flag. */
  favorite: boolean;
}

/** Only the first `iris-ask` fence of a reply can be an ask. */
export const REPLY_ASK_INDEX = 0;

/** The ask a reply holds as an `iris-ask` fence: `index` is the fence's position among the reply's `iris-ask` fences (only the first counts, so 0). */
export interface ReplyAskRef {
  askId: string;
  index: number;
}

/** A line of a chat elsewhere (`POST /v1/posts` `chat`, or where the factory put a memo with a receiver). */
export interface ChatRef {
  number: number;
  message: number;
  title: string;
  url: string;
}

export interface Memo {
  id: string;
  mode: MemoMode;
  device: string;
  startedAt: string;
  state: MemoState;
  failedStep: Step | null;
  error: string | null;
  segmentCount: number | null;
  /** Written by the steps; null until the step that produces it has run. */
  audioSeconds: number | null;
  transcript: string | null;
  /** The destination name of a memo from before Hermes decided (`hermes`, `journal`, `herdr`); null on every new memo. */
  route: string | null;
  destinationRef: string | null;
  replyText: string | null;
  /**
   * The sender's shown name when the memo is a post (`src/post/`): a message an agent put into the conversation, whose body is
   * `replyText` and which has no transcript; null for a turn of the owner.
   */
  from: string | null;
  /** A post sent with `notify: "quiet"`: no banner anywhere. False for every other memo. */
  quiet: boolean;
  /** The receiver the memo names instead of Hermes; null for Hermes and every post. */
  to: Receiver | null;
  /**
   * The chat line elsewhere a post came from, or the line the factory stored a memo with a receiver as; null for every other memo and
   * while it is not delivered. No `url` when the factory has no Console address.
   */
  chat: (Omit<ChatRef, "url"> & { url?: string }) | null;
  /** The reply's Mermaid blocks that rendered, by block index; blocks that did not render stay code blocks and are absent. */
  replyBlocks: ReplyBlock[];
  /** The reply's valid artifacts, kind then index (`show` before `doc`); invalid fences stay code blocks and are absent. */
  replyArtifacts: ReplyArtifact[];
  /** The ask of origin `reply` of this memo, whatever its state (`ask`'s own state says if it is open); null when the reply held none. Derived, never patched. */
  replyAsk: ReplyAskRef | null;
  summary: Summary | null;
  /**
   * What the speaker said or asked, in the transcript's language (at most `GIST_MAX`); written by `summarize` only when the
   * transcript is longer than `GIST_MIN_TRANSCRIPT`, null otherwise and while the step has not run.
   */
  transcriptGist: string | null;
  /**
   * The Hermes session of the memo: set as its `act` turn starts (a fresh memo's own session, so equal to its id), or at
   * creation for a memo that continues a thread. Null before then.
   */
  threadId: string | null;
  /**
   * The model preset the memo's turn runs on (`memo/presets.ts`): the id the client asked for, or the default when it asked for
   * none or an unknown one, kept as written when the preset leaves the configuration. Null when no presets are configured and on
   * memos from before they existed.
   */
  preset: string | null;
  /** What Hermes called the memo (`normalizeKind`); null before `act`, in mode `transcribe` and when the reply carried no block. */
  kind: string | null;
  /** The headline of Hermes's iris block (`HEADLINE_MAX`); `notify`'s fallback when the summary is missing. Null before `act` and without a block. Not on the wire. */
  hermesHeadline: string | null;
  /** The tool names Hermes used in the turn (`normalizeActions`), first seen first; empty when none or unknown. */
  actions: string[];
  /**
   * What the agent did in the turn, one entry per tool it ran or line it said between tools, in order, at most `STEPS_MAX`
   * (`memo/step-label.ts`); empty when none, unknown or the memo is from before steps were kept.
   */
  activity: ToolStep[];
  /** He stopped the turn: `replyText` is what had streamed up to then, and no alert announces it. */
  stopped: boolean;
  /** The pictures the memo came with, in the order the client sent them (`MemoImage`); empty for a memo without. */
  images: MemoImage[];
  /** User flags (swipe actions): handled, starred, and when it was archived. None of them affects the pipeline. */
  done: boolean;
  favorite: boolean;
  archivedAt: string | null;
  /** Soft delete: set by `DELETE`, cleared by restore; the sweeper purges the memo `PURGE_AFTER_MS` later. */
  deletedAt: string | null;
  createdAt: string;
  updatedAt: string;
}

/** How long a soft-deleted memo stays restorable before the sweeper purges it. The one definition. */
export const PURGE_AFTER_MS = 10 * 60 * 1000;

/** How long a conversation is kept from its last memo; a favorite (or a thread with a favorite turn) is kept for ever. The one definition. */
export const MEMO_RETENTION_MS = 30 * 24 * 60 * 60 * 1000;

/** How long a failed memo keeps its audio, so `POST /retry` from `transcribe` still has it. A notified memo keeps none. */
export const FAILED_AUDIO_KEPT_MS = 7 * 24 * 60 * 60 * 1000;

/** Whether a memo's audio may be gone: it was transcribed and notified, or it failed `FAILED_AUDIO_KEPT_MS` ago. A soft-deleted memo is the purger's. */
export function isAudioExpired(params: {
  memo: Pick<Memo, "state" | "updatedAt" | "deletedAt">;
  nowMs: number;
}): boolean {
  const { memo, nowMs } = params;
  if (memo.deletedAt !== null) return false;
  if (memo.state === "notified") return true;
  return memo.state === "failed" && Date.parse(memo.updatedAt) + FAILED_AUDIO_KEPT_MS <= nowMs;
}

/** A `receiving` memo whose last segment (or creation) is younger than this is a take in progress; /health counts it busy. */
export const TAKE_ACTIVE_MS = 120_000;

/** When a soft-deleted memo is purged (ISO), or null for a memo that is not deleted. */
export function purgeAt(memo: Pick<Memo, "deletedAt">): string | null {
  return memo.deletedAt === null
    ? null
    : new Date(Date.parse(memo.deletedAt) + PURGE_AFTER_MS).toISOString();
}

/**
 * Only a memo the pipeline is done with, or has not started (`receiving`: a cancelled take), may be deleted:
 * the runner never touches it again.
 */
export function isDeletable(state: MemoState): boolean {
  return (
    state === "receiving" || state === "notified" || state === "failed" || state === "needs_route"
  );
}

/** One picture of a memo: the id of its stored copy (`media/images.ts`) and that copy's size in pixels. */
export interface MemoImage {
  id: string;
  width: number;
  height: number;
}

/** The most pictures one memo carries (the wire schema repeats it, the request is a 400 beyond it). */
export const MAX_MEMO_IMAGES = 6;

/** The text of a memo that came with pictures only, by the app's language: the one definition. */
export function picturesOnlyText(language: string | undefined): string {
  return language?.toLowerCase().startsWith("en") === true
    ? "Take a look at the picture."
    : "Schau dir das Bild an.";
}

/** The user flags `PATCH /memos/:id` sets; an absent key is left as it is. */
export interface MemoFlags {
  done?: boolean | undefined;
  favorite?: boolean | undefined;
  archived?: boolean | undefined;
}

/**
 * Typed instead of spoken: such a memo is created past `receiving` and never passes `received`, so it
 * has no segment count. The one definition; the wire carries it as `typed`.
 */
export function isTyped(memo: Pick<Memo, "segmentCount" | "state">): boolean {
  return memo.segmentCount === null && memo.state !== "receiving";
}

/** The memo columns a handler may set when its step completes. */
export type MemoColumnPatch = Partial<
  Pick<
    Memo,
    | "audioSeconds"
    | "transcript"
    | "destinationRef"
    | "replyText"
    | "summary"
    | "transcriptGist"
    | "threadId"
    | "kind"
    | "hermesHeadline"
    | "actions"
    | "activity"
    | "stopped"
    | "chat"
  >
>;

/**
 * The thread a memo was created to continue, else null. A fresh memo's session is named after the memo, so its `threadId`
 * equals its id once its `act` turn started and says nothing about what the client asked for.
 */
export function continuedThread(memo: Pick<Memo, "id" | "threadId">): string | null {
  return memo.threadId !== null && memo.threadId !== memo.id ? memo.threadId : null;
}

/**
 * A Hermes session is `hermes` (`chat` rows are from before the modes folded into one and stay readable); a transcript
 * continued with further recordings is `transcript` (its id is its first memo's id, Hermes is never involved).
 */
export const THREAD_KINDS = ["chat", "hermes", "transcript"] as const;
export type ThreadKind = (typeof THREAD_KINDS)[number];

/** A Hermes session that one or more memos ran in, or a transcript made of several recordings. */
export interface Thread {
  id: string;
  kind: ThreadKind;
  title: string;
  /** The preset of the thread's latest turn, which the Hermes session runs on now; null before one ran on a preset. */
  preset: string | null;
  /** What that session was asked to run on (`requestOf` as JSON); null from before it was stored. */
  presetRun: string | null;
  createdAt: string;
  updatedAt: string;
  lastMemoId: string | null;
  /** The posts after the read mark, which every device shares. */
  unread: number;
}
/**
 * What a collapsed history row says about the conversation it stands for (a thread with at least two live memos, or one with a post): `id` is the
 * first live memo (opening it shows the whole conversation, as any memo of the thread does), `title` the first turn's
 * headline, else the thread's title (always the thread's with a post), `turns` the live memos, `favorite` whether any of them
 * is a favorite, `unread` the posts after the read mark.
 */
export interface Conversation {
  id: string;
  title: string;
  turns: number;
  favorite: boolean;
  unread: number;
}

/** First characters of a thread's first transcript. */
const THREAD_TITLE_MAX = 60;

/** The first ~60 characters of a transcript, whitespace collapsed: a thread's title. */
export function threadTitle(transcript: string): string {
  const text = transcript.replace(/\s+/g, " ").trim();
  return text.length > THREAD_TITLE_MAX
    ? `${text.slice(0, THREAD_TITLE_MAX - 1).trimEnd()}…`
    : text;
}

/** One turn of a thread as Iris recorded it: what was said (the memo's transcript), answered (its reply) or posted. */
export interface ThreadMessage {
  memoId: string;
  role: "user" | "assistant" | "agent";
  /** The sender's shown name, on a post (role `agent`) only. */
  from?: string;
  /** Markdown for an assistant or agent message. */
  content: string;
  createdAt: string;
}

/**
 * A thread's messages from its memos, in the memos' order: each memo contributes its transcript as a `user` message and, once
 * `act` returned one, its reply as an `assistant` message. A memo that has no transcript yet, or whose reply is empty (the
 * destination did not answer, or the memo failed before `act`), contributes only what it has. `repliedAt` is when `act` finished
 * (the reply's time); the memo's last update stands in when it is unknown. A post is one `agent` message, dated when it landed.
 */
export function threadMessages(turns: { memo: Memo; repliedAt: string | null }[]): ThreadMessage[] {
  return turns.flatMap(({ memo, repliedAt }): ThreadMessage[] => {
    if (memo.from !== null) {
      return [
        {
          memoId: memo.id,
          role: "agent",
          from: memo.from,
          content: memo.replyText ?? "",
          createdAt: memo.createdAt,
        },
      ];
    }
    return spokenMessages(memo, repliedAt);
  });
}

/**
 * Places `extra` (oldest first) among `base` by time: each goes before the first message of `base` that is not earlier (at the same
 * instant a call's speech comes first: it led to the turn), so the order of `base` is never changed, only added to. Both lists are returned as they are when `extra` is empty.
 */
export function mergeByTime(base: ThreadMessage[], extra: ThreadMessage[]): ThreadMessage[] {
  if (extra.length === 0) return base;
  const merged = [...base];
  let from = 0;
  for (const message of extra) {
    let at = merged.findIndex((m, i) => i >= from && m.createdAt >= message.createdAt);
    if (at === -1) at = merged.length;
    merged.splice(at, 0, message);
    from = at + 1;
  }
  return merged;
}

function spokenMessages(memo: Memo, repliedAt: string | null): ThreadMessage[] {
  return [
    ...(memo.transcript && memo.transcript.trim() !== ""
      ? [
          {
            memoId: memo.id,
            role: "user" as const,
            content: memo.transcript,
            createdAt: memo.createdAt,
          },
        ]
      : []),
    ...(memo.replyText && memo.replyText.trim() !== ""
      ? [
          {
            memoId: memo.id,
            role: "assistant" as const,
            content: memo.replyText,
            createdAt: repliedAt ?? memo.updatedAt,
          },
        ]
      : []),
  ];
}

/**
 * A thread as the destination reports it, which alone decides its identity: upserted into `threads`, and `memos.thread_id`
 * set to its id with the step's patch.
 */
export interface ThreadUpsert {
  /** The destination's session id (Hermes). */
  id: string;
  kind: ThreadKind;
  /** Only used when the thread is new; a thread keeps the title of its first transcript. */
  title: string;
  /** The preset the turn ran on: the thread's current one from now on. Absent leaves the stored one. */
  preset?: string | null;
  /** That preset's request as JSON (`requestOf`). Absent leaves the stored one. */
  presetRun?: string | null;
}

/**
 * What a step writes atomically with its completion: memo columns, and for `act` the thread it ran in (`thread` upserts the row;
 * `memos.thread_id` is set from it).
 */
export type MemoPatch = MemoColumnPatch & {
  thread?: ThreadUpsert;
};

export interface StepRecord {
  step: Step;
  status: "running" | "done" | "failed";
  startedAt: string;
  finishedAt: string | null;
  error: string | null;
  usage: unknown;
  costUsd: number | null;
  /** Tries the step has used, 1 when it never needed a retry. */
  attempts: number;
}

interface Transition {
  from: MemoState;
  to: MemoState;
}

/** The pipeline of every memo that runs `act`; the states `routed` and `needs_route` are only ever read (old rows). */
const TRANSITIONS: Partial<Record<Step, Transition>> = {
  ingest: { from: "receiving", to: "received" },
  transcribe: { from: "received", to: "transcribed" },
  act: { from: "transcribed", to: "acted" },
  summarize: { from: "acted", to: "summarized" },
  notify: { from: "summarized", to: "notified" },
};

const ACT_STEPS: readonly Step[] = ["ingest", "transcribe", "act", "summarize", "notify"];

/** Mode `transcribe` stops after the transcript: `summarize` (the memo's title) runs straight from `transcribed`, no `act` row exists. */
const TRANSCRIBE_ONLY_STEPS: readonly Step[] = ["ingest", "transcribe", "summarize", "notify"];

/** The steps a memo of `mode` goes through, in pipeline order; the pipeline of every memo, old ones included. */
export function stepsOf(mode: MemoMode, to: Receiver | null): readonly Step[] {
  return runsAct(mode, to) ? ACT_STEPS : TRANSCRIBE_ONLY_STEPS;
}

function transitionOf(step: Step, mode: MemoMode, to: Receiver | null): Transition {
  if (!stepsOf(mode, to).includes(step)) {
    throw new IllegalTransitionError(`step ${step} does not run in mode ${mode}`);
  }
  if (step === "summarize" && !runsAct(mode, to)) return { from: "transcribed", to: "summarized" };
  const transition = TRANSITIONS[step];
  if (!transition) throw new IllegalTransitionError(`step ${step} has no transition`);
  return transition;
}

/**
 * Steps whose permanent failure does not fail the memo: the step row stays `failed` (error and attempts kept) and the memo
 * moves on to the next step. The result they produce is an extra, not the point of the memo.
 */
const OPTIONAL_STEPS: readonly Step[] = ["summarize"];

export function isOptionalStep(step: Step): boolean {
  return OPTIONAL_STEPS.includes(step);
}

/** The state a memo moves to when the optional `step` failed for good: the one the step would have advanced to. */
export function stateAfter(step: Step): MemoState {
  const transition = TRANSITIONS[step];
  if (!transition) throw new IllegalTransitionError(`step ${step} has no transition`);
  return transition.to;
}

const HANDLER_STEPS: readonly HandlerStep[] = ["transcribe", "act", "summarize", "notify"];

export class IllegalTransitionError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "IllegalTransitionError";
  }
}

/** The handler step to run from `state`, or null when the runner has nothing to do there. */
export function nextStep(params: {
  state: MemoState;
  mode: MemoMode;
  to: Receiver | null;
}): HandlerStep | null {
  const { state, mode, to } = params;
  return (
    HANDLER_STEPS.find(
      (step) => stepsOf(mode, to).includes(step) && transitionOf(step, mode, to).from === state,
    ) ?? null
  );
}

/** The runner stops for good here. */
export function isTerminal(state: MemoState): boolean {
  return state === "notified" || state === "failed";
}

/** A result long-poll can answer. `needs_route` is a state of old rows only: nothing moves a memo there any more. */
export function isResultReady(state: MemoState): boolean {
  return isTerminal(state) || state === "needs_route";
}

/** The state a retry from `step` resets the memo to. */
export function stateBefore(params: {
  step: Step;
  mode: MemoMode;
  to: Receiver | null;
}): MemoState {
  return transitionOf(params.step, params.mode, params.to).from;
}

function stepIndex(step: Step): number {
  return STEPS.indexOf(step);
}

/** `step` and every later step of the full timeline (old `route` and `summarize` rows included), in order. */
export function stepsFrom(step: Step): Step[] {
  return STEPS.slice(stepIndex(step));
}

/**
 * The step a retry from `from` may start at, given where the memo failed: any step of its pipeline up to the failed one. An
 * old memo that failed at `route` or `summarize` (steps no pipeline has any more) counts as failed at the next step of the
 * pipeline, so it retries from `act` or `notify`.
 */
export function canRetryFrom(params: {
  from: Step;
  failedStep: Step;
  mode: MemoMode;
  to: Receiver | null;
}): boolean {
  const { from, failedStep, mode, to } = params;
  const failedAt = stepsOf(mode, to).find((step) => stepIndex(step) >= stepIndex(failedStep));
  return failedAt !== undefined && stepIndex(from) <= stepIndex(failedAt);
}

/** The state after `step` succeeds from `state`; throws when the move is not in the table. */
export function advance(params: {
  state: MemoState;
  step: Step;
  mode: MemoMode;
  to: Receiver | null;
}): MemoState {
  const { state, step, mode, to } = params;
  const t = transitionOf(step, mode, to);
  if (state !== t.from) {
    throw new IllegalTransitionError(`step ${step} cannot run from state ${state}`);
  }
  return t.to;
}

/** Longest `kind` the memo keeps, in code points. */
const KIND_MAX = 24;
/** Longest headline kept from Hermes's block, in code points (the alert and Live Activity limit). */
export const HEADLINE_MAX = 60;
/** Longest summary detail line, in code points (agw `triage`'s `detail` cap, and the clipped transcript `notify` falls back to). */
export const DETAIL_MAX = 240;
/** Longest `transcriptGist`, in code points. */
export const GIST_MAX = 240;
/** A transcript this long (code points) or shorter is shown whole: it gets no gist. */
const GIST_MIN_TRANSCRIPT = 400;

/** Whether `summarize` writes a `transcriptGist` for this transcript. */
export function needsGist(transcript: string): boolean {
  return Array.from(transcript).length > GIST_MIN_TRANSCRIPT;
}
/** The most tool names a memo keeps. */
const ACTIONS_MAX = 12;

/** Cuts to `max` code points with an ellipsis (trailing space dropped first), never splitting a surrogate pair. */
export function clipCodePoints(text: string, max: number): string {
  const points = Array.from(text);
  if (points.length <= max) return text;
  return `${points
    .slice(0, max - 1)
    .join("")
    .trimEnd()}…`;
}

/** A memo kind as stored and as `?kind=` filters: trimmed, lower-case, cut to `KIND_MAX` code points; null when nothing is left. */
export function normalizeKind(raw: string): string | null {
  const kind = Array.from(raw.trim().toLowerCase()).slice(0, KIND_MAX).join("").trim();
  return kind === "" ? null : kind;
}

/** Tool names, deduplicated in first-seen order and cut to `ACTIONS_MAX`; blank names are dropped. */
export function normalizeActions(names: readonly string[]): string[] {
  const seen = new Set<string>();
  for (const name of names) {
    const trimmed = name.trim();
    if (trimmed !== "") seen.add(trimmed);
  }
  return [...seen].slice(0, ACTIONS_MAX);
}
