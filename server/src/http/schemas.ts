import { CALL_REASONS } from "../call/call.js";
import { POST_NOTIFY } from "../post/post.js";
import { t } from "elysia";
import { PRESET_EFFORTS } from "../memo/presets.js";
import {
  ASK_ORIGINS,
  ASK_STATES,
  ASK_TEXT_MODES,
  MAX_ANSWER_TEXT,
  MAX_ASK_OPTIONS,
  OUTCOME_TONES,
} from "../ask/ask.js";
import type { TSchema } from "typebox";
import { MEMO_ERROR_CODES } from "../memo/errors.js";
import {
  MAX_STALE_AFTER,
  MIN_STALE_AFTER,
  PIN_TONES,
  type PinContent as PinContentValue,
} from "../pin/pin.js";
import { MEMO_MODES, MEMO_STATES, STEPS, THREAD_KINDS } from "../memo/memo.js";
import { showSpecJsonSchema } from "../memo/show-spec-schema.js";
import { SPEECH_VARIANTS } from "../memo/speech-text.js";
import { APNS_ENVS, PLATFORMS } from "../ports/devices.js";
import { TELEMETRY_MAX_RECORDS } from "../telemetry/limits.js";

// Every request and response shape on the wire, in one file. Pure TypeBox (no Transform or custom
// codec) so they export to JSON Schema as they are. Response schemas mirror what `serialize.ts`
// emits field for field; the serializers stay the single mapping from domain to wire.
// The deliberate exception to "pure" is a number in a query schema: it uses `t.Numeric`, because
// query strings arrive as text. `GET /events` (SSE) and the binary routes
// (`/memos/:id/audio`, `/memos/:id/speech`, `/memos/:id/assets/:assetId`) have no JSON success body; the guard's 401 is the
// plain text "Unauthorized".

// Elysia coerces its own `t.Integer` when it composes a route, so numeric strings pass; this stays a plain number.
const Int = t.Number({ multipleOf: 1 });
const Nullable = t.Nullable;
const Step = t.UnionEnum([...STEPS]);
// `UnionEnum` defaults a missing value to its first member; a missing request `mode` must be a 400, not "auto".
const RequestMode = t.UnionEnum([...MEMO_MODES], { default: undefined });

// ── Errors ───────────────────────────────────────────────────────────────────

export const ErrorBody = t.Object({
  error: t.UnionEnum([...MEMO_ERROR_CODES]),
  message: t.String(),
});

// The 422 of `complete` and of a typed memo: `missing_segments` lists the segment indexes a recording lacks, `unknown_image` the
// references of `images` no upload answers for; the other field is omitted.
export const UnprocessableError = t.Object({
  error: t.UnionEnum(["missing_segments", "unknown_image"]),
  message: t.String(),
  missing: t.Optional(t.Array(Int)),
  unknown: t.Optional(t.Array(t.String())),
});

export const TooLargeError = t.Object({
  error: t.Literal("too_large"),
  message: t.String(),
  maxBytes: Int,
});

// ── Memos ────────────────────────────────────────────────────────────────────

const AssetIds = t.Object({ light: t.String(), dark: t.String() });

/** One picture of a memo: its position (`GET /memos/:id/images/:index`) and the size of the stored copy in pixels. */
const MemoImage = t.Object({ index: Int, width: Int, height: Int });

/**
 * A ```mermaid fence of the reply that rendered. `index` counts the reply's mermaid fences from zero in document order, so a
 * fence that did not render leaves a gap and stays a code block. `width` and `height` are points; the PNGs are drawn at twice
 * that (capped at 4096 px). The ids name files under `GET /memos/:id/assets/:assetId`.
 */
export const ReplyBlock = t.Object({
  index: Int,
  kind: t.Literal("mermaid"),
  width: Int,
  height: Int,
  svg: AssetIds,
  png: AssetIds,
});

/**
 * A typed artifact of the reply: an `iris-show` spec (JSON) or an `iris-doc` document (markdown or html), fetched from
 * `GET /memos/:id/assets/:assetId`. `index` counts the reply's fences of the same kind from zero in document order, so an
 * invalid fence leaves a gap and stays a code block. `bytes` is the size of the file; `title` and `format` are omitted when unknown
 * (`format` is only set on a document). A `doc` without `format` is a factory card (`artifact=<id>`): `bytes` 0, no file
 * behind `assetId`; the app opens the Console page of the fence's id.
 */
export const ReplyArtifact = t.Object({
  index: Int,
  kind: t.UnionEnum(["show", "doc"]),
  title: t.Optional(t.String()),
  format: t.Optional(t.UnionEnum(["markdown", "html"])),
  assetId: t.String(),
  bytes: Int,
});

/**
 * The ask a reply holds as an `iris-ask` fence: `askId` names it (`GET /asks/:id` says whether it is still open, answered or withdrawn)
 * and `index` is the fence's position among the reply's `iris-ask` fences (only the first can be an ask, so 0). An invalid fence has none
 * and stays a code block.
 */
export const ReplyAskRef = t.Object({ askId: t.String(), index: Int });

/**
 * One step of what Hermes did in a turn: a tool it ran (`tool` is its action name, the same names as `actions`) or, as `commentary`,
 * a line of its own between tools. `step` numbers the steps of a turn from 1 and a step keeps its number across states. `title` and
 * `detail` are made by rules, at most 80 characters each, and never hold a path, an argument value or what looks like a secret;
 * `ms` is how long the tool ran, absent while it runs.
 */
const toolStepFields = {
  step: Int,
  tool: t.String(),
  state: t.UnionEnum(["started", "done", "failed"]),
  title: t.String(),
  detail: t.Optional(t.String()),
  ms: t.Optional(Int),
};

export const ToolStep = t.Object(toolStepFields);

export const Summary = t.Object({ headline: t.String(), detail: t.String(), spoken: t.String() });

/**
 * A collapsed list row's conversation. `id` is the first live memo of the thread: opening it shows the whole conversation, and it stays the
 * row's identity when a reply makes another memo the newest. `title` is the first turn's headline, else the thread's title. `turns` counts
 * the live memos. On such an item `favorite` is true when any turn is a favorite.
 */
// `unread` counts the posts after the read mark; omitted when there is none.
export const Conversation = t.Object({
  id: t.String(),
  title: t.String(),
  turns: Int,
  unread: t.Optional(Int),
});

/** A line of a chat elsewhere: the chat's number and title, the message's number in it and the address that opens it. */
const ChatRef = t.Object({
  number: t.Number({ multipleOf: 1, minimum: 1 }),
  message: t.Number({ multipleOf: 1, minimum: 1 }),
  title: t.String({ minLength: 1, maxLength: 200 }),
  url: t.String({ maxLength: 500, pattern: "^https?://\\S+$" }),
});

/** A factory chat a memo is for instead of Hermes: an existing chat, or a new one of a product. */
const ChatReceiver = t.Union([
  t.Object({ chat: t.Number({ multipleOf: 1, minimum: 1 }) }),
  t.Object({ product: t.String({ minLength: 1, maxLength: 64 }) }),
]);

const memoFields = {
  id: t.String(),
  mode: t.UnionEnum([...MEMO_MODES]),
  device: t.String(),
  startedAt: t.String(),
  state: t.UnionEnum([...MEMO_STATES]),
  failedStep: Nullable(Step),
  error: Nullable(t.String()),
  segmentCount: Nullable(Int),
  audioSeconds: Nullable(t.Number()),
  transcript: Nullable(t.String()),
  // The destination of a memo from before Hermes decided (`hermes`, `journal`, `herdr`); null on every newer one.
  route: Nullable(t.String()),
  destinationRef: Nullable(t.String()),
  replyText: Nullable(t.String()),
  // The sender's shown name, on a post only (`POST /posts`): an agent's message, whose body is `replyText`.
  from: t.Optional(t.String()),
  // Only `true`, on a post sent quiet: a client that banners memos itself shows none for it.
  quiet: t.Optional(t.Literal(true)),
  // The receiver the memo names instead of Hermes; omitted, never null, for Hermes.
  to: t.Optional(ChatReceiver),
  // The chat line elsewhere a post came from (`POST /posts` `chat`), or the one a memo with `to` was delivered as; omitted, never null, otherwise.
  chat: t.Optional(ChatRef),
  // Present only when the reply has Mermaid blocks that rendered; omitted, never empty or null, otherwise.
  replyBlocks: t.Optional(t.Array(ReplyBlock)),
  // Present only when the reply has valid `iris-show` / `iris-doc` fences; omitted, never empty or null, otherwise.
  replyArtifacts: t.Optional(t.Array(ReplyArtifact)),
  // Present only when the reply holds a valid `iris-ask` fence; omitted, never null, otherwise. It stays once the ask is closed.
  replyAsk: t.Optional(ReplyAskRef),
  summary: Nullable(Summary),
  // What the speaker said or asked, at most 240 characters, in the transcript's language; written with the summary only when the
  // transcript is longer than 400 characters, null otherwise (show the transcript whole) and null on memos from before it existed.
  transcriptGist: Nullable(t.String()),
  // Present once the memo belongs to a Hermes session (chat or not): set as its `act` turn starts, or at creation for a memo that
  // continues a thread; omitted, never null, otherwise. A transcribe memo carries it once it is a part of a continued transcript
  // (the first memo's id, on the first memo too).
  threadId: t.Optional(t.String()),
  // The model preset (`GET /v1/presets`) the memo's turn runs on; omitted, never null, when the server has no presets and on memos from before them.
  preset: t.Optional(t.String()),
  // Present only on an item of a collapsed list (`GET /memos?collapse=thread`) that stands for a conversation (a thread with at least
  // two live memos): the item is then the conversation's newest memo; omitted, never null, otherwise.
  conversation: t.Optional(Conversation),
  // Present (and `true`) only for a typed memo, one created from text; omitted for a recording.
  typed: t.Optional(t.Literal(true)),
  // What Hermes called the memo (lower-case, at most 24 characters); omitted, never null, when it reported none.
  kind: t.Optional(t.String()),
  // The tool names Hermes used in the turn, first used first, at most 12, names only; omitted, never empty or null, otherwise.
  actions: t.Optional(t.Array(t.String())),
  // The pictures the memo came with, in the order they were sent (`GET /memos/:id/images/:index`); omitted, never empty or null, otherwise.
  images: t.Optional(t.Array(MemoImage)),
  // What Hermes did in the turn, step by step (the `memo.activity` shape without `id` and `attempt`), at most 60; on a memo's detail and on the
  // memos of a conversation, never on a list; omitted, never empty or null, otherwise and on memos from before steps were kept.
  activity: t.Optional(t.Array(ToolStep)),
  // Only `true`: he stopped the turn, and `replyText` is what had streamed up to then (`POST /memos/:id/stop`).
  stopped: t.Optional(t.Literal(true)),
  // User flags, always present. `archived` is derived from the archive time, which stays server-side.
  done: t.Boolean(),
  favorite: t.Boolean(),
  archived: t.Boolean(),
  // Present only while the memo is soft-deleted: when it was deleted and when the purger removes it (10 minutes later);
  // `POST /memos/:id/restore` undoes the delete until then.
  deletedAt: t.Optional(t.String()),
  purgeAt: t.Optional(t.String()),
  createdAt: t.String(),
  updatedAt: t.String(),
};

export const Memo = t.Object(memoFields);

export const StepRecord = t.Object({
  step: Step,
  status: t.UnionEnum(["running", "done", "failed"]),
  startedAt: t.String(),
  finishedAt: Nullable(t.String()),
  error: Nullable(t.String()),
  usage: t.Unknown(),
  costUsd: Nullable(t.Number()),
  attempts: t.Number({ multipleOf: 1, minimum: 1 }),
});

/** The reply text streamed so far while `act` runs; a client drops `memo.delta` events of the same `attempt` with `seq` <= this one. */
const PartialReply = t.Object({ attempt: Int, seq: Int, text: t.String() });

/** The memo plus its step timeline; `segmentCount` is never null here. `partialReply` is present only while `act` has streamed visible text. */
export const MemoDetail = t.Object({
  ...memoFields,
  segmentCount: Int,
  steps: t.Array(StepRecord),
  partialReply: t.Optional(PartialReply),
});

// ── Threads ──────────────────────────────────────────────────────────────────

const ThreadKind = t.UnionEnum([...THREAD_KINDS]);

/** A Hermes session that memos ran in; `kind` is `hermes` for every new one, `chat` only on rows from before the modes folded into one. */
export const Thread = t.Object({
  id: t.String(),
  kind: ThreadKind,
  title: t.String(),
  // The preset of the thread's latest turn, the one its Hermes session runs on now; omitted, never null, until a turn ran on one.
  preset: t.Optional(t.String()),
  createdAt: t.String(),
  updatedAt: t.String(),
  lastMemoId: Nullable(t.String()),
  // Posts after the read mark (`POST /threads/:id/read`), which every device shares.
  unread: Int,
});

export const ThreadList = t.Object({ items: t.Array(Thread), nextCursor: Nullable(t.String()) });

/**
 * One turn of the conversation, from the thread's own memos: a memo's transcript (`user`), its reply (`assistant`, markdown) or a
 * post an agent put there (`agent`, markdown, with the sender's name in `from`).
 */
export const ThreadMessage = t.Object({
  memoId: t.String(),
  role: t.UnionEnum(["user", "assistant", "agent"]),
  from: t.Optional(t.String()),
  content: t.String(),
  createdAt: t.String(),
});

/**
 * The thread, the memos that ran in it (oldest first) and the conversation they make up. Iris owns this data: nothing is read
 * from Hermes, so the response never depends on it.
 */
export const ThreadDetail = t.Object({
  thread: Thread,
  memos: t.Array(Memo),
  messages: t.Array(ThreadMessage),
});

/**
 * One page of history, newest first. Soft-deleted memos appear in none; archived ones only when the `archived` filter is on.
 */
export const MemoList = t.Object({
  items: t.Array(Memo),
  nextCursor: Nullable(t.String()),
});

/** One reply artifact of a live memo in the artifact list; `title` is its own, else the memo's headline (null when neither); `threadTitle` is its conversation's. */
export const ArtifactItem = t.Object({
  memoId: t.String(),
  threadId: Nullable(t.String()),
  assetId: t.String(),
  kind: t.UnionEnum(["show", "doc"]),
  format: Nullable(t.UnionEnum(["markdown", "html"])),
  title: Nullable(t.String()),
  threadTitle: Nullable(t.String()),
  createdAt: t.String(),
  favorite: t.Boolean(),
});
/** `GET /artifacts`: one page, newest memo first; `nextCursor` is null on the last page. */
export const ArtifactList = t.Object({
  items: t.Array(ArtifactItem),
  nextCursor: Nullable(t.String()),
});
export const ArtifactListQuery = t.Object({
  limit: t.Optional(t.Numeric()),
  cursor: t.Optional(t.String()),
  // Case-insensitive substring of the title or of the memo's headline.
  q: t.Optional(t.String({ maxLength: 200 })),
});

export const MemoIdParams = t.Object({ id: t.String() });
// `summary` speaks the triage line, `full` the whole reply; absent keeps the default (the whole reply up to 600 characters, else the summary).
// `UnionEnum` defaults a missing value to its first member; an absent variant must stay absent.
export const SpeechQuery = t.Object({
  variant: t.Optional(t.UnionEnum([...SPEECH_VARIANTS], { default: undefined })),
});
export const AssetParams = t.Object({ id: t.String(), assetId: t.String() });
export const ImageParams = t.Object({
  id: t.String(),
  index: t.String({ pattern: "^[0-9]{1,2}$" }),
});
export const SegmentParams = t.Object({
  id: t.String(),
  n: t.String({ pattern: "^[0-9]{1,7}$" }),
});

// `threadId` continues that thread: in a Hermes mode the memo is delivered into its Hermes session, in mode `transcribe` it is a further
// part of the transcript whose first memo has that id (404 for an unknown thread, 409 `conflict` for a thread of the other kind).
// `preset` is a preset id of `GET /v1/presets`: an unknown id runs on the default (never a 400, so an old client keeps working after the
// configuration changes); omitted, a continuation keeps the preset its conversation last asked for (the newest live memo's, else the thread's) and any other memo runs on the default.
const PresetId = t.String({ minLength: 1, maxLength: 64 });
// `images` are references of `POST /v1/uploads` (0 to 6, Hermes modes only): an unknown one is 422 `unknown_image` naming it, a set whose
// stored copies together exceed 8 MiB is 413. A typed memo may carry pictures alone: its text is then a fixed line in `language` (the app's
// language, English for a code that starts with `en`, else German).
const ImageRefs = t.Array(t.String({ pattern: "^iris-image:[0-9a-f]{32}$" }), { maxItems: 6 });
// The receiver instead of Hermes; the last one named wins until `complete`.
const RequestReceiver = t.Union([t.Literal("hermes"), ...ChatReceiver.anyOf]);

export const CreateMemoBody = t.Object({
  id: t.String(),
  mode: RequestMode,
  startedAt: t.String(),
  threadId: t.Optional(t.String({ minLength: 1 })),
  preset: t.Optional(PresetId),
  to: t.Optional(RequestReceiver),
});
export const CreateTextMemoBody = t.Object({
  id: t.String(),
  mode: RequestMode,
  startedAt: t.String(),
  threadId: t.Optional(t.String({ minLength: 1 })),
  preset: t.Optional(PresetId),
  // No minLength/maxLength: the rule applies to the trimmed text, counted in Unicode code points, which a
  // schema length on the raw string cannot express. The service answers 400 for 0 or more than 20 000 (0 is fine with `images`).
  text: t.String({
    description:
      "Trimmed server-side; 1 to 20000 Unicode code points after trimming, else 400; empty is allowed with images.",
  }),
  images: t.Optional(ImageRefs),
  language: t.Optional(t.String({ minLength: 2, maxLength: 35 })),
  to: t.Optional(RequestReceiver),
});
// The last `preset` wins until `complete`, so a pick made while recording replaces the one the take started with.
export const CompleteBody = t.Object({
  segmentCount: Int,
  preset: t.Optional(PresetId),
  // A non-empty list replaces the references of an earlier call while the memo is still `receiving`; a replay of a completed memo changes nothing.
  images: t.Optional(ImageRefs),
  to: t.Optional(RequestReceiver),
});

/** One model preset the owner can pick; never the provider or a key name behind it. */
export const PresetItem = t.Object({
  id: t.String(),
  label: t.String(),
  detail: t.String(),
  default: t.Boolean(),
  // The model's id, the name to show for it and the reasoning effort; each omitted when the preset names none.
  model: t.Optional(t.String()),
  modelName: t.Optional(t.String()),
  effort: t.Optional(t.String()),
});
export const PresetModel = t.Object({ id: t.String(), name: t.String() });
/**
 * `GET /presets`: the presets in force in their order, exactly one of them the default, with the models and efforts that can be chosen.
 * `items` alone, empty, when the server has no presets; `modelsUnavailable` in place of `models` when Hermes's list cannot be read.
 */
export const PresetList = t.Object({
  items: t.Array(PresetItem),
  models: t.Optional(t.Array(PresetModel)),
  modelsUnavailable: t.Optional(t.Literal(true)),
  efforts: t.Optional(t.Array(t.String())),
});
// `PUT /presets` replaces the list: 1 to 5 entries, exactly one default (checked like `IRIS_MODEL_PRESETS`). `id` names the entry
// being kept or edited; a new one leaves it out. `UnionEnum` would default a missing effort to its first member.
export const PresetReplaceBody = t.Object({
  items: t.Array(
    t.Object({
      id: t.Optional(t.String({ minLength: 1, maxLength: 32 })),
      model: t.String({ minLength: 1, maxLength: 120 }),
      effort: t.UnionEnum([...PRESET_EFFORTS], { default: undefined }),
      default: t.Optional(t.Boolean()),
    }),
    { minItems: 1, maxItems: 5 },
  ),
});
// `UnionEnum` defaults a missing value to its first member; a missing `from` must be a 400, not "ingest".
export const RetryBody = t.Object({
  from: t.UnionEnum([...STEPS], {
    default: undefined,
    description:
      "The step to re-run from. 400 `bad_request` for a typed memo's `transcribe` (no recording) and for a step the memo's pipeline does not have (`transcribe`, `act`, `summarize`, `notify`; mode `transcribe` without a receiver runs only `transcribe`, `summarize` and `notify`, an old memo that failed at `route` retries from `act`). 409 `bad_state` unless the memo `failed`, or is `notified` with `from: \"summarize\"` and its `summarize` step failed (the step is optional).",
  }),
});
/** `PATCH /memos/:id`: at least one flag, nothing else (400). */
export const FlagsBody = t.Object(
  {
    done: t.Optional(t.Boolean()),
    favorite: t.Optional(t.Boolean()),
    archived: t.Optional(t.Boolean()),
  },
  { additionalProperties: false, minProperties: 1 },
);

export const ListQuery = t.Object({
  limit: t.Optional(t.Numeric()),
  cursor: t.Optional(t.String()),
  // Search text: transcript, headlines, reply and thread title, case/umlaut-insensitive, each term a prefix, terms ANDed; a typo is corrected when nothing matches.
  q: t.Optional(t.String({ maxLength: 200 })),
  // `UnionEnum` defaults a missing value to its first member; an absent filter must stay absent.
  state: t.Optional(t.UnionEnum([...MEMO_STATES], { default: undefined })),
  // `favorite=true` keeps the favorites. `archived=true` lists only the archived memos (without it they are hidden).
  // Only `true` is a value; the filter is off by omitting it.
  favorite: t.Optional(t.Literal("true")),
  archived: t.Optional(t.Literal("true")),
  // The memo's kind, exact after the same normalisation as the stored one (trimmed, lower-case, cut to 24 characters).
  kind: t.Optional(t.String()),
  // `thread=true` keeps the memos of a conversation: a thread (Hermes session) with at least two live memos, i.e. one that was continued.
  thread: t.Optional(t.Literal("true")),
  // `collapse=thread` lists each conversation once, as its newest memo (with `conversation`); `q`, `favorite` and the cursor see the whole conversation.
  collapse: t.Optional(t.Literal("thread")),
  // `transcripts=only` keeps the transcript-only memos (mode `transcribe` without a receiver), `exclude` everything else (conversations, old memos, memos for a chat). With `collapse=thread` it reads the item.
  transcripts: t.Optional(t.UnionEnum(["only", "exclude"], { default: undefined })),
});
/** `?scope=thread` on `PATCH`, `DELETE` and `restore`: the change covers every live memo of the memo's thread (restore: the memos deleted with it). */
export const ScopeQuery = t.Object({ scope: t.Optional(t.Literal("thread")) });
export const ThreadIdParams = t.Object({ id: t.String() });
export const ThreadListQuery = t.Object({
  limit: t.Optional(t.Numeric()),
  cursor: t.Optional(t.String()),
});
export const ResultQuery = t.Object({ wait: t.Optional(t.Numeric()) });

/** The `data:` payload of both `memo.updated` and `memo.done` on `GET /events`. */
export const MemoEventPayload = t.Object({
  id: t.String(),
  state: t.UnionEnum([...MEMO_STATES]),
  step: Nullable(Step),
  failedStep: Nullable(Step),
  error: Nullable(t.String()),
  at: t.String(),
});

/** `memo.delta` on `GET /events`: the next piece of the reply while `act` runs. A new `attempt` means act restarted: reset the buffer. `seq` starts at 1 per attempt. A client resets its streamed buffer when `attempt` changes AND whenever its `/v1/events` stream reconnects (then it refetches the detail's `partialReply`): `attempt` is an in-memory per-memo counter that restarts at 1 after a server restart. */
export const MemoDeltaPayload = t.Object({
  id: t.String(),
  attempt: Int,
  seq: Int,
  text: t.String(),
});

/** `memo.activity` on `GET /events`: a step of what Hermes is doing, sent when it starts and again when it is done or failed. */
export const MemoActivityPayload = t.Object({
  id: t.String(),
  attempt: Int,
  ...toolStepFields,
});

// ── Devices ──────────────────────────────────────────────────────────────────

/** Identity is the authenticated device; `name` is only a display label. Omitted or empty tokens keep the stored ones, `null` clears. */
export const RegisterDeviceBody = t.Object({
  name: t.String({ minLength: 1 }),
  platform: t.UnionEnum([...PLATFORMS]),
  apnsToken: t.Optional(Nullable(t.String())),
  apnsEnv: t.Optional(Nullable(t.UnionEnum([...APNS_ENVS]))),
  pushToStartToken: t.Optional(Nullable(t.String())),
});

/** The registration as the client sees it: token presence, never the tokens. */
export const Device = t.Object({
  device: t.String(),
  name: t.String(),
  platform: t.UnionEnum([...PLATFORMS]),
  apnsEnv: Nullable(t.UnionEnum([...APNS_ENVS])),
  hasApnsToken: t.Boolean(),
  hasPushToStartToken: t.Boolean(),
  registeredAt: t.String(),
});

export const ActivityTokenBody = t.Object({
  token: t.String({ pattern: "^[0-9a-fA-F]+$", maxLength: 1024 }),
});

// ── Stats ────────────────────────────────────────────────────────────────────

/** `days` is an integer 1..365 (default 30 when absent); anything else is a 400 `bad_request`. Elysia coerces the query text. */
export const StatsQuery = t.Object({
  days: t.Optional(t.Number({ multipleOf: 1, minimum: 1, maximum: 365 })),
});
export const StatsResponse = t.Object({
  days: Int,
  /** First and last local day of the window (server time zone), `YYYY-MM-DD`, inclusive. */
  from: t.String(),
  to: t.String(),
  // `kind` is null for a memo with none: mode `transcribe`, a failed memo, an old one.
  perDay: t.Array(t.Object({ date: t.String(), kind: Nullable(t.String()), count: Int })),
  perWeek: t.Array(t.Object({ weekStart: t.String(), count: Int })),
  stepMedians: t.Array(
    t.Object({ step: Step, kind: Nullable(t.String()), medianMs: Int, samples: Int }),
  ),
  costPerKind: t.Array(t.Object({ kind: Nullable(t.String()), costUsd: t.Number(), memos: Int })),
});

// ── Service ──────────────────────────────────────────────────────────────────

export const HealthResponse = t.Object({
  status: t.UnionEnum(["ok", "degraded", "draining"]),
  version: t.String(),
  reasons: t.Array(t.String()),
  degraded: t.Array(t.String()),
  inflight: Int,
});

export const WhoamiResponse = t.Object({ device: t.String() });

/**
 * `GET /v1/capabilities`: what an app may offer right now. `calls`: a voice call is switched on and can be opened. `factory`:
 * the address of the software factory's Console, where an app sends a memo's words itself; absent when none is configured.
 */
// `chats`: a memo may name a factory chat as its receiver (`to`); omitted otherwise.
export const Capabilities = t.Object({
  calls: t.Boolean(),
  factory: t.Optional(t.String()),
  chats: t.Optional(t.Literal(true)),
});

// ── Telemetry ────────────────────────────────────────────────────────────────

const TraceId = t.String({ pattern: "^[0-9a-f]{32}$" });
const SpanId = t.String({ pattern: "^[0-9a-f]{16}$" });
/** ISO 8601 UTC, `2026-10-27T12:00:00.250Z`; the clients send milliseconds, up to nanoseconds is read. */
const Timestamp = t.String({
  pattern: "^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}(\\.\\d{1,9})?Z$",
});
const TelemetryAttributes = t.Record(t.String(), t.Union([t.String(), t.Number(), t.Boolean()]));

export const TelemetryResource = t.Object({
  serviceName: t.UnionEnum(["iris-ios", "iris-macos"]),
  deviceName: t.String({ minLength: 1 }),
  appVersion: t.String({ minLength: 1 }),
});

export const TelemetrySpan = t.Object({
  traceId: TraceId,
  spanId: SpanId,
  parentSpanId: t.Optional(SpanId),
  name: t.String({ minLength: 1 }),
  startTime: Timestamp,
  endTime: Timestamp,
  status: t.UnionEnum(["unset", "ok", "error"]),
  attributes: TelemetryAttributes,
});

export const TelemetryLog = t.Object({
  timestamp: Timestamp,
  severity: t.UnionEnum(["info", "warn", "error"]),
  body: t.String(),
  traceId: t.Optional(TraceId),
  attributes: TelemetryAttributes,
});

/**
 * The client span/log relay (TDD §8). `traceId` is the memo UUID without dashes where the record belongs to a
 * memo. `dropped` counts the records the client discarded on buffer overflow since its previous batch. Delivery is
 * at-least-once and the server does not de-duplicate (`(traceId, spanId)` identifies a span).
 */
export const TelemetryBatch = t.Object({
  resource: TelemetryResource,
  spans: t.Array(TelemetrySpan, { maxItems: TELEMETRY_MAX_RECORDS }),
  logs: t.Array(TelemetryLog, { maxItems: TELEMETRY_MAX_RECORDS }),
  dropped: t.Number({ multipleOf: 1, minimum: 0 }),
});

export const TelemetryResponse = t.Object({
  accepted: t.Object({ spans: Int, logs: Int }),
});

// ── Uploads ──────────────────────────────────────────────────────────────────

/** `POST /v1/uploads`: the reference a document puts in `![alt](ref)` or `<img src="ref">`, and the size of the stored copy. */
export const UploadResponse = t.Object({
  ref: t.String({ pattern: "^iris-image:[0-9a-f]{32}$" }),
  width: Int,
  height: Int,
});

// ── Notify ───────────────────────────────────────────────────────────────────

/** `POST /v1/notify`: a banner that belongs to no memo, sent by an agent. The caps are the push payload's (`notify/payloads.ts`). */
export const NotifyBody = t.Object({
  title: t.String({ minLength: 1, maxLength: 100 }),
  body: t.String({ minLength: 1, maxLength: 200 }),
  /** Replaces an earlier banner with the same key (the APNs collapse id, at most 64 bytes). */
  key: t.Optional(t.String({ minLength: 1, maxLength: 64, pattern: "^[A-Za-z0-9._:-]+$" })),
});

export const NotifyResponse = t.Object({ delivered: Int });

// ── Asks ─────────────────────────────────────────────────────────────────────

// An ISO 8601 instant with a zone (`Z` or `+01:00`); stored and answered as UTC with milliseconds.
const AskTime = t.String({
  pattern: "^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}(:\\d{2}(\\.\\d{1,9})?)?(Z|[+-]\\d{2}:\\d{2})$",
});
/** `PUT /devices/presence`: the Mac is in use until this instant (the server counts at most five minutes of it); `null` says it no longer is. */
export const PresenceBody = t.Object({ activeUntil: Nullable(AskTime) });

const AskOptionId = t.String({ minLength: 1, maxLength: 40, pattern: "^[A-Za-z0-9._-]+$" });

/**
 * An ask's attachment: one `iris-show` spec (`contracts/schema/artifacts.show-spec.json`, 64 KiB), or a document within the
 * `iris-doc` limits (title 1..200, content up to 200 KiB).
 */
const AskAttachment = t.Union([
  t.Object({
    format: t.UnionEnum(["markdown", "html"]),
    title: t.String({ minLength: 1, maxLength: 200 }),
    content: t.String({ minLength: 1 }),
  }),
  t.Unsafe<Record<string, unknown>>(showSpecJsonSchema()),
]);

/**
 * `POST /v1/asks`. The schema checks the shapes; the server refuses with a message that says how to fix it: a question not ending
 * in "?", one option, no options without text "required", two recommended, duplicate option ids or labels, a fallback naming no
 * option or a destructive one, a time in the past.
 */
export const CreateAskBody = t.Object({
  /** Idempotent per token: the same key and body answer the stored ask (200), another body 409. */
  key: t.String({ minLength: 1, maxLength: 128 }),
  /** The sender's shown name. */
  from: t.String({ minLength: 1, maxLength: 40 }),
  question: t.String({ minLength: 1, maxLength: 160 }),
  /** Markdown. */
  context: t.Optional(t.String({ minLength: 1, maxLength: 4000 })),
  attachment: t.Optional(AskAttachment),
  options: t.Optional(
    t.Array(
      t.Object({
        id: AskOptionId,
        label: t.String({ minLength: 1, maxLength: 40 }),
        detail: t.Optional(t.String({ minLength: 1, maxLength: 140 })),
        recommended: t.Optional(t.Boolean()),
        destructive: t.Optional(t.Boolean()),
      }),
      { maxItems: MAX_ASK_OPTIONS },
    ),
  ),
  // `UnionEnum` defaults a missing value to its first member; a missing `text` is "optional", which the server applies.
  text: t.Optional(t.UnionEnum([...ASK_TEXT_MODES], { default: undefined })),
  /** What the sender does unanswered, at `at`: Iris shows it and lapses the ask then; it applies nothing. */
  fallback: t.Optional(t.Object({ option: AskOptionId, at: AskTime })),
  expiresAt: t.Optional(AskTime),
  url: t.Optional(t.String({ maxLength: 2048, pattern: "^https?://" })),
});

const AskAnswer = t.Object({
  option: Nullable(t.String()),
  text: Nullable(t.String()),
  /** The device that answered. */
  device: t.String(),
  at: t.String(),
});

/**
 * An ask as every client reads it. `state`: `open`, `answered`, `lapsed` (its fallback or expiry time passed; the sender applies
 * its own fallback) or `withdrawn` (the sender took it back). `outcome` is what the sender reported came of it. `origin` is `api`
 * for an ask a sender put with `POST /asks` and `reply` for one a reply held as a fence: that one carries the `memoId` of the reply
 * and the `threadId` of its conversation, and answering it creates the next turn of that conversation.
 */
export const Ask = t.Object({
  id: t.String(),
  origin: t.UnionEnum([...ASK_ORIGINS]),
  // Present only on an ask of origin `reply`; omitted, never null, otherwise.
  memoId: t.Optional(t.String()),
  threadId: t.Optional(t.String()),
  from: t.String(),
  question: t.String(),
  context: Nullable(t.String()),
  attachment: Nullable(AskAttachment),
  options: t.Array(
    t.Object({
      id: t.String(),
      label: t.String(),
      detail: Nullable(t.String()),
      recommended: t.Boolean(),
      destructive: t.Boolean(),
    }),
  ),
  text: t.UnionEnum([...ASK_TEXT_MODES]),
  fallback: Nullable(t.Object({ option: t.String(), at: t.String() })),
  expiresAt: Nullable(t.String()),
  url: Nullable(t.String()),
  state: t.UnionEnum([...ASK_STATES]),
  createdAt: t.String(),
  closedAt: Nullable(t.String()),
  answer: Nullable(AskAnswer),
  outcome: Nullable(
    t.Object({ text: t.String(), tone: t.UnionEnum([...OUTCOME_TONES]), at: t.String() }),
  ),
});

/** Open asks first, the soonest fallback or expiry first (none last), then every other ask oldest first. */
export const AskList = t.Object({ items: t.Array(Ask) });

export const AskListQuery = t.Object({
  state: t.Optional(t.UnionEnum([...ASK_STATES], { default: undefined })),
});
export const AskIdParams = t.Object({ id: t.String() });

/** At least an option or a text, as the ask's `text` allows; a blank text counts as none. */
export const AnswerAskBody = t.Object({
  option: t.Optional(AskOptionId),
  text: t.Optional(t.String({ minLength: 1, maxLength: MAX_ANSWER_TEXT })),
});

export const AskOutcomeBody = t.Object({
  text: t.String({ minLength: 1, maxLength: 200 }),
  tone: t.UnionEnum([...OUTCOME_TONES], { default: undefined }),
});

/** 409 of an answer or a withdraw: `conflict` when another answer stands, `bad_state` when the ask is closed otherwise; `ask` as it stands. */
export const AskClosedError = t.Object({
  error: t.UnionEnum(["conflict", "bad_state"]),
  message: t.String(),
  ask: Ask,
});

/** `ask.updated` on `GET /events`: an ask was created, closed or got an outcome; clients refetch it. */
export const AskEventPayload = t.Object({ id: t.String(), state: t.UnionEnum([...ASK_STATES]) });

// ── Pins ─────────────────────────────────────────────────────────────────────

/** `:key` of `/pins/:key`: 1..64 of lowercase letters, digits, `.`, `_` and `-`. */
export const PinKeyParams = t.Object({
  key: t.String({ minLength: 1, maxLength: 64, pattern: "^[a-z0-9._-]+$" }),
});

/** A pin's content: one `iris-show` spec (`contracts/schema/artifacts.show-spec.json`, 64 KiB), or a document (up to 200 KiB). */
const PinContent = t.Union([
  t.Object({
    format: t.UnionEnum(["markdown", "html"]),
    content: t.String({ minLength: 1 }),
  }),
  t.Unsafe<Record<string, unknown>>(showSpecJsonSchema()),
]);

/**
 * `PUT /v1/pins/:key`: the whole card, replacing the stored one. A union reports only its first branch's fault, so the route
 * takes `content` as any object (`PutPinBody`) and the server checks it against the contract below and refuses with the path of
 * the fault (400); a new key past 20 pins is 409. `PutPinContract` is the same body with the strict `content`: what the contract
 * exports and the fixtures satisfy.
 */
const putPinBody = <C extends TSchema>(content: C) =>
  t.Object({
    title: t.String({ minLength: 1, maxLength: 60 }),
    /** The sender's shown name. */
    from: t.String({ minLength: 1, maxLength: 40 }),
    /** The one line shown while the card is collapsed. */
    summary: t.Optional(t.String({ minLength: 1, maxLength: 120 })),
    tone: t.Optional(t.UnionEnum([...PIN_TONES], { default: undefined })),
    content,
    /** Seconds since the last put after which the card shows as stale. */
    staleAfter: t.Optional(
      t.Number({ multipleOf: 1, minimum: MIN_STALE_AFTER, maximum: MAX_STALE_AFTER }),
    ),
  });

export const PutPinBody = putPinBody(t.Unsafe<PinContentValue>(t.Record(t.String(), t.Unknown())));
export const PutPinContract = putPinBody(PinContent);

const PinHead = {
  key: t.String(),
  title: t.String(),
  from: t.String(),
  summary: Nullable(t.String()),
  tone: Nullable(t.UnionEnum([...PIN_TONES])),
  /** `show` (a spec), `markdown` or `html` (a document): what `content` holds. */
  kind: t.UnionEnum(["show", "markdown", "html"]),
  staleAfter: Nullable(Int),
  /** True when `staleAfter` seconds passed since `checkedAt`, at the moment of the read. */
  stale: t.Boolean(),
  createdAt: t.String(),
  /** When the card last changed. */
  updatedAt: t.String(),
  /** When a producer last sent the card, changed or not. */
  checkedAt: t.String(),
};

/** A pin in the list: no `content`, fetch `GET /pins/:key` for it. */
export const PinListItem = t.Object(PinHead);

/** A pin with its card. */
export const Pin = t.Object({ ...PinHead, content: PinContent });

/** In order of first creation. */
export const PinList = t.Object({ items: t.Array(PinListItem) });

/** `pin.updated` on `GET /events`: a pin was created, replaced or deleted; clients refetch it (404: it is gone). */
export const PinEventPayload = t.Object({ key: t.String() });

// ── Posts ────────────────────────────────────────────────────────────────────

/**
 * `POST /v1/posts`: a message an agent puts into a conversation. `body` is Markdown of at most 64 KiB and may carry the fences
 * of a reply (`iris-show`, `iris-doc`).
 */
export const CreatePostBody = t.Object({
  /** The sender's shown name. */
  from: t.String({ minLength: 1, maxLength: 40 }),
  /** Titles a new conversation and the push; without it the body's first line does. */
  title: t.Optional(t.String({ minLength: 1, maxLength: 100 })),
  body: t.String({ minLength: 1 }),
  /** The sender's key of a standing conversation, per token; without it the post opens a conversation of its own. */
  conversation: t.Optional(t.String({ minLength: 1, maxLength: 64 })),
  /** `push` (the default) alerts the owner's devices once; `quiet` sends nothing. */
  notify: t.Optional(t.UnionEnum([...POST_NOTIFY], { default: undefined })),
  /**
   * The id of the memo this post answers: it lands in that memo's conversation, over `conversation`. A memo that is unknown, deleted,
   * without a conversation or part of a transcript falls back to `conversation`, and is 404 without one.
   */
  replyTo: t.Optional(t.String({ minLength: 1, maxLength: 64 })),
  /** Where the answer came from; the post's memo carries it as `chat`. */
  chat: t.Optional(ChatRef),
  /** Idempotent per token: the same key and body answer the stored post (200), another body 409. */
  key: t.Optional(t.String({ minLength: 1, maxLength: 128 })),
});

/** A stored post: `id` is the message's id (a memo's), `conversationId` the thread it is in (`GET /threads/:id`). */
export const Post = t.Object({
  id: t.String(),
  conversationId: t.String(),
  createdAt: t.String(),
});

/** `thread.updated` on `GET /events`: a post landed in a conversation or its read mark moved; clients refetch it. */
export const ThreadEventPayload = t.Object({ id: t.String(), unread: Int });

// ── Calls ────────────────────────────────────────────────────────────────────

const CallReason = t.UnionEnum([...CALL_REASONS]);
const CallLanguageEnum = t.UnionEnum(["de", "en"]);

/**
 * `POST /v1/calls`: starts a live voice call. Send exactly one of `offer` (the phone's SDP offer: the audio then flows between the
 * phone and the provider) and `transport` (`{type: "websocket"}`: a session with no media path, for runs without a phone). `conversationId`
 * continues that conversation (404 when unknown); without it a new conversation begins, whose id is the call's. `language` is the
 * device's: English when it starts with `en`, German otherwise.
 */
export const StartCallBody = t.Object({
  offer: t.Optional(t.String({ minLength: 1, maxLength: 100_000 })),
  transport: t.Optional(t.Object({ type: t.Literal("websocket") })),
  conversationId: t.Optional(t.String({ minLength: 1, maxLength: 64 })),
  language: t.Optional(t.String({ minLength: 2, maxLength: 16 })),
});

/**
 * One call. `id` is also the id of the call's entry in the conversation (a memo of kind `call`, whose headline carries the length),
 * and `conversationId` the conversation its speech and its Hermes turns are in (`GET /threads/:id`). `seconds` and `endedAt` are null
 * while it is live; `reason` says why it ended.
 */
export const Call = t.Object({
  id: t.String(),
  conversationId: t.String(),
  state: t.UnionEnum(["live", "ended"]),
  language: CallLanguageEnum,
  startedAt: t.String(),
  endedAt: Nullable(t.String()),
  seconds: Nullable(Int),
  reason: Nullable(CallReason),
});

/** The answer to `POST /v1/calls`: the call, the SDP answer of a WebRTC call and the door's caps in seconds (a call that reaches one ends with that reason). */
export const StartedCall = t.Object({
  ...Call.properties,
  answer: t.Optional(t.String()),
  limits: t.Object({ maxSeconds: Int, idleSeconds: Int }),
});

/** What the caller said (`owner`) and what the voice model said (`voice`), in order. */
export const CallMessage = t.Object({
  role: t.UnionEnum(["owner", "voice"]),
  content: t.String(),
  createdAt: t.String(),
});

/**
 * What the call cost, derived at read (docs/http-api.md **Calls**): the voice, Hermes (its turns and the warm-up) and both together.
 * `complete` is false while the call is live or a part is still to come. `unknownParts` above zero: a part will never be known and
 * counts as zero.
 */
export const CallCost = t.Object({
  voiceUsd: Nullable(t.Number()),
  hermesUsd: t.Number(),
  totalUsd: Nullable(t.Number()),
  complete: t.Boolean(),
  turns: Int,
  incompleteTurns: Int,
  unknownParts: Int,
});

/**
 * How calm and how fast an ended call was: `talkOvers` counts the voice beginning over the caller, `overlapMs` what both spoke,
 * `answers` per Hermes turn the time from his last word to the result's first (null: never said).
 */
export const CallTiming = t.Object({
  talkOvers: Int,
  overlapMs: Int,
  answers: t.Array(t.Object({ memoId: t.String(), ms: Nullable(Int) })),
});

export const CallDetail = t.Object({
  call: Call,
  messages: t.Array(CallMessage),
  cost: CallCost,
  timing: t.Optional(CallTiming),
});

export const CallIdParams = t.Object({ id: t.String({ minLength: 1, maxLength: 64 }) });

/** `call.updated` on `GET /events`: the call started, said something, got a progress line from Hermes or ended; `activity` is that line (null when none), `tasks` the requests Hermes has taken and not answered. */
export const CallEventPayload = t.Object({
  id: t.String(),
  state: t.UnionEnum(["live", "ended"]),
  reason: Nullable(CallReason),
  activity: Nullable(t.String()),
  tasks: t.Number({ multipleOf: 1, minimum: 0 }),
});
