import { join } from "node:path";
import { z } from "zod";
import {
  clipCodePoints,
  HEADLINE_MAX,
  normalizeActions,
  normalizeKind,
  threadTitle,
  type MemoMode,
} from "../memo/memo.js";
import { estimateTurnCostUsd, roundUsd } from "../memo/pricing.js";
import { createStepTracker, type ToolLabelRule } from "../memo/step-label.js";
import type { ModelCatalog, PresetRequest } from "../memo/presets.js";
import { visiblePrefix } from "../memo/progress.js";
import type {
  Delivery,
  DeliveryMeta,
  DeliveryMode,
  DeliveryProgress,
  Destination,
} from "../ports/destination.js";
import { dataUrlOf, type StoredImage } from "../ports/images.js";
import { fetchFailure, hangGuardFailure, httpFailure } from "../ports/transient.js";
import { log } from "../telemetry/log.js";
import { withSpan } from "../telemetry/trace.js";
import { SseIdleError, readSseFrames, type SseFrame } from "./sse.js";

const DEFAULT_IDLE_MS = 300_000;
// Plain request timeout for the quick session POST; the chat turn itself has no wall-clock cap.
const SESSION_TIMEOUT_MS = 30_000;
// The model list sits in front of a screen: a slow one is cut.
const MODELS_TIMEOUT_MS = 5_000;
// `GET /api/model/options` (hermes-agent `build_model_options_payload`, read live 2027-01-02): `provider` is the one Hermes runs
// on, and its row among `providers` holds the models it offers.
const ModelOptions = z.object({
  provider: z.string(),
  providers: z.array(z.object({ slug: z.string(), models: z.array(z.string()).default([]) })),
});
// One read of the session's counters is bookkeeping: a hung one is cut after this.
const SESSION_READ_TIMEOUT_MS = 5_000;

/** The message of the throwaway turn a call starts with (`warmUp`). */
export const WARM_UP_MESSAGE =
  "Warm-up before a call, not from the owner: reply with the single word ok and run no tool.";

/** The `source` of every Iris session. */
const SOURCE = "iris";

/**
 * Sent as the per-turn `system_message` of every turn, new session or continuation: Hermes appends it to the session's system
 * prompt for that turn only and does not persist it, so each reply into a thread sends it again. It names the Iris turn and the
 * `iris` skill's contract (the reply ends in one ```iris block, `parseIrisBlock`). Hermes folds an unknown `source` into
 * `api_server`, so this message, not the source, is what tells it the turn comes from Iris.
 */
export const IRIS_SYSTEM_MESSAGE =
  "This turn comes from Iris: the message is a transcript of the owner's voice memo (German or English, speech-to-text errors likely). Follow the iris skill, which is already loaded in your system prompt: decide what the memo is, act with your skills (a side effect only when the memo asks for one), and end your reply with exactly one ```iris block.";

/** What the owner picked in an older app build, as one extra line; `auto` and `hermes` pick nothing. */
const PICKED: Partial<Record<MemoMode, string>> = {
  chat: "Chat.",
  journal: "Journal.",
  tab: "Tab.",
};

/**
 * The model fields of a chat turn. Hermes keeps the model a session started on but not the effort (`model_options` applies per
 * turn), so `withModel`, the first turn of a conversation, names provider and model and every turn names the effort. A request that
 * names nothing adds no field: no request at all is today's body.
 */
function modelFields(model: PresetRequest | undefined, withModel: boolean) {
  if (!model) return {};
  return {
    ...(withModel && model.provider !== undefined && { provider: model.provider }),
    ...(withModel && model.model !== undefined && { model: model.model }),
    ...effortOptions(model.effort),
  };
}

const effortOptions = (effort: PresetRequest["effort"]) =>
  effort === undefined ? {} : { model_options: { reasoning_effort: effort } };

/**
 * The `message` of a turn: the transcript and the memo's id (so an answer from elsewhere can name it, `POST /v1/posts` `replyTo`), or
 * with pictures a list of parts, that text first and then one `data:` URL per picture (the OpenAI shape Hermes's chat endpoint takes).
 * The id goes here, never into the system message: a line that changes there loses Hermes' prompt cache.
 */
function chatMessage(params: {
  memoId: string;
  transcript: string;
  images: readonly StoredImage[];
}) {
  const { memoId, transcript, images } = params;
  const text = `${transcript}\n\n[Memo: ${memoId}, not part of the words, never copied]`;
  if (images.length === 0) return text;
  return [
    { type: "text", text },
    ...images.map((image) => ({
      type: "image_url",
      image_url: { url: dataUrlOf(image) },
    })),
  ];
}

/**
 * Sent instead of `IRIS_SYSTEM_MESSAGE` for a task of a live call: the message is what the call's voice model took from the owner, and
 * the iris skill's call reference (its `Mode: call` line) says how to answer, spoken part first.
 */
const AGENDA_SCRIPT = join(import.meta.dir, "../../../scripts/agenda.ts");

// He waits on the line and every model call costs seconds, so the everyday lookups are named here: without them Hermes loads
// skills and reads `--help` first. The same bytes every turn of one deploy, so the prompt cache holds.
const IRIS_CALL_SYSTEM_MESSAGE = [
  "This turn comes from Iris: the owner is on a live voice call, and the message is a task its voice model took from him (German or English, speech-to-text errors likely). Follow the iris skill, which is already loaded in your system prompt, and its call reference, then end your reply with exactly one ```iris block.",
  "He is waiting. For these lookups run the command in your first step: load no other skill for them, read no --help, and if you load the call reference, do it in that same step.",
  `- Appointments, work and private: \`bun ${AGENDA_SCRIPT} N\` lists N days from today in local time (2 = today and tomorrow, at most 56), \`bun ${AGENDA_SCRIPT} YYYY-MM\` a whole month, however far off. For a month or any day further off run the month form once, and no other calendar command.`,
  "- Tasks: `argo productivity get-ticktick-projects`, then `argo productivity get-ticktick-projects-by-project-id-data --projectId <id>` (the inbox id is `inbox`).",
  "- Mail that needs him: `argo mail topics --needsMe true --order recent`.",
  "Mode: call",
].join("\n");

/** The `system_message` of a turn in `mode`. */
export function systemMessage(mode: DeliveryMode): string {
  if (mode === "call") return IRIS_CALL_SYSTEM_MESSAGE;
  const picked = PICKED[mode];
  return picked === undefined
    ? IRIS_SYSTEM_MESSAGE
    : `${IRIS_SYSTEM_MESSAGE}\nThe owner picked: ${picked}`;
}

// Extra keys (an old `spoken`) are ignored: the spoken line and the summary are triage's (`summarize`), not Hermes's.
const IrisBlock = z.object({ kind: z.string(), headline: z.string() });

// The tag must stand alone (not ```irisfoo); the block may start on the next line or right after the tag on one line.
const IRIS_FENCE = /```iris(?=[\s{])[ \t]*\r?\n?([\s\S]*?)```/g;

export interface IrisBlockResult {
  /** The reply without the last ```iris fence and the whitespace before it. */
  reply: string;
  /** Null when there was no valid block; `invalid` then says why (never the content). */
  meta: { kind: string | null; headline: string | null } | null;
  invalid?: string;
}

/**
 * Takes the last ```iris fence of the final reply: parsed leniently (extra keys ignored; no fence, bad JSON or a missing key is
 * "no block"), and cut out of the reply either way, since a machine block is never the answer. `kind` is normalised
 * (`normalizeKind`), the headline clipped to `HEADLINE_MAX`; a blank headline is none, so `notify` falls back to the transcript.
 */
export function parseIrisBlock(reply: string): IrisBlockResult {
  const fences = [...reply.matchAll(IRIS_FENCE)];
  const last = fences.at(-1);
  if (!last || last.index === undefined) return { reply, meta: null, invalid: "missing_block" };
  const before = reply.slice(0, last.index).trimEnd();
  const stripped = `${before}${reply.slice(last.index + last[0].length)}`.trimEnd();

  let json: unknown;
  try {
    json = JSON.parse(last[1] ?? "");
  } catch {
    return { reply: stripped, meta: null, invalid: "invalid_json" };
  }
  const parsed = IrisBlock.safeParse(json);
  if (!parsed.success) {
    const keys = [...new Set(parsed.error.issues.map((issue) => issue.path.join(".") || "(root)"))];
    return { reply: stripped, meta: null, invalid: `invalid_shape: ${keys.join(", ")}` };
  }
  const headline = clipCodePoints(parsed.data.headline.trim(), HEADLINE_MAX);
  return {
    reply: stripped,
    meta: {
      kind: normalizeKind(parsed.data.kind),
      headline: headline === "" ? null : headline,
    },
  };
}

const AssistantCompleted = z.object({
  content: z.string(),
  partial: z.boolean(),
  interrupted: z.boolean(),
});
// Every way a turn ends names its usage: a stopped one ends `run.cancelled`, an unfinished one `run.failed` (hermes-agent
// `_handle_session_chat_stream`, `run.{status}`).
const RUN_END_EVENTS: ReadonlySet<string> = new Set([
  "run.completed",
  "run.cancelled",
  "run.failed",
]);
// The cache and call counts are optional: the session stream's `usage` carries only the three token totals today (hermes-agent
// `_finish_turn_result`), the run stream's also the cache counts (`api_server_runs.py` `_USAGE_FIELDS`).
const RunCompleted = z.object({
  usage: z
    .object({
      input_tokens: z.number(),
      output_tokens: z.number(),
      total_tokens: z.number(),
      cache_read_tokens: z.number().nullish(),
      cache_write_tokens: z.number().nullish(),
      api_calls: z.number().nullish(),
    })
    .nullish(),
});
// `GET /api/sessions/{id}` answers `{object: "hermes.session", session: {...}}` (hermes-agent `_session_response`, read live
// 2026-11-20): the session's running totals over all its turns, with the cache counts and the number of model calls that
// `run.completed` lacks.
// `auxiliary_usage` (single-session read only, hermes-agent docs/gateway-http-api.md "Auxiliary usage of a session") holds
// what the counters beside it leave out: title, compression, vision, approval and background review requests, one row per
// task, model and billing provider, running totals like the counters. Its `input_tokens` are the uncached ones and its
// `reasoning_tokens` are inside `output_tokens`. `[]` is none recorded; an absent field is a read Hermes failed.
const AuxiliaryRow = z.object({
  task: z.string(),
  model: z.string(),
  billing_provider: z.string().nullish(),
  input_tokens: z.number(),
  output_tokens: z.number(),
  cache_read_tokens: z.number(),
  cache_write_tokens: z.number(),
});
type AuxiliaryRow = z.infer<typeof AuxiliaryRow>;
const SessionCounters = z.object({
  session: z.object({
    model: z.string().nullish(),
    cache_read_tokens: z.number().nullish(),
    cache_write_tokens: z.number().nullish(),
    api_call_count: z.number().nullish(),
    // An unreadable list costs only its own share, never the counters beside it.
    auxiliary_usage: z.array(AuxiliaryRow).nullish().catch(undefined),
  }),
});
// `tool.started` frames carry the tool's name and its arguments at the top level (hermes-agent `gateway/platforms/api_server.py`,
// `_tool_progress`). The arguments are read for one tool only: `skill_view`, whose `name` is the skill Hermes loaded.
const AssistantDelta = z.object({ delta: z.string() });
const ToolStarted = z.object({
  tool_name: z.string(),
  args: z.unknown().optional(),
  preview: z.string().nullish(),
});
// `tool.completed` and `tool.failed` name the tool only: their `args` and `preview` are null (docs/research/2026-11-hermes-frames.md).
const ToolEnded = z.object({ tool_name: z.string() });
// `assistant.commentary`: the agent's own words between tool calls.
const Commentary = z.object({ text: z.string() });

/** The skill whose load every Iris turn starts with: not something Hermes did for the memo. */
const IRIS_SKILL = "iris";

/**
 * What a `tool.started` frame adds to `actions`: the tool's name, except for `skill_view` (hermes-agent `tools/skills_tool.py`
 * `skill_view(name, file_path, …)`), where it is the loaded skill's name (`args.name`, a string only; a `<plugin>:` prefix and any
 * path are cut to the last segment) and the `iris` skill itself or a call without a usable name adds nothing. Never any other
 * argument.
 */
export function actionOf(frame: { tool_name: string; args?: unknown }): string | null {
  if (frame.tool_name !== "skill_view") return frame.tool_name;
  const { args } = frame;
  const name =
    typeof args === "object" && args !== null ? (args as { name?: unknown }).name : undefined;
  if (typeof name !== "string") return null;
  const skill = name.split(":").at(-1)?.split("/").at(-1)?.trim() ?? "";
  return skill === "" || skill === IRIS_SKILL ? null : skill;
}
/** Hermes's tools that only look something up. A terminal command or a script is not one: it cannot be told what it does. */
const READ_TOOLS = new Set([
  "read_file",
  "search_files",
  "session_search",
  "skill_view",
  "skills_list",
  "web_crawl",
  "web_extract",
  "web_search",
]);
const ErrorEvent = z.object({ message: z.string() });
// Every event of a turn names its run, which `POST /v1/runs/{id}/stop` takes.
const RunScoped = z.object({ run_id: z.string().min(1) });

/** A turn while its stream is read: what a stop needs. */
interface RunningTurn {
  runId: string | null;
  /** The delta text so far, joined. */
  text: string;
  stopRequested: boolean;
}

function runIdOf(frame: SseFrame): string | null {
  try {
    return RunScoped.safeParse(JSON.parse(frame.data)).data?.run_id ?? null;
  } catch {
    // An unreadable frame is judged by its own reader.
    return null;
  }
}

interface SessionTotals {
  model: string | null;
  cacheReadTokens: number;
  cacheWriteTokens: number;
  apiCalls: number;
  /** Null: the read did not carry the auxiliary rows. */
  auxiliary: AuxiliaryRow[] | null;
}

/** A session that was just created has run no turn: its totals are zero. */
const NO_TURNS: SessionTotals = {
  model: null,
  cacheReadTokens: 0,
  cacheWriteTokens: 0,
  apiCalls: 0,
  auxiliary: [],
};
const ErrorEnvelope = z.object({ error: z.object({ message: z.string().min(1) }) });

export interface HermesDestinationOptions {
  baseUrl: string;
  token: string;
  fetch?: typeof fetch;
  /** Aborts the chat turn when Hermes sends no bytes for this long (default 5 min). */
  idleMs?: number;
  /** Plain words for known tool calls (`IRIS_TOOL_LABELS`); none: every step is titled by the rules in `memo/step-label.ts`. */
  toolLabels?: readonly ToolLabelRule[] | undefined;
  /** Milliseconds, for the duration of a step; default `performance.now`. */
  now?: () => number;
}

/**
 * Hermes names a pre-stream failure in an OpenAI error envelope; its message is the failure. Any other body may echo the
 * request (transcript, reply), so the step error gets a code of ours and the log its length, never the text.
 */
async function failureMessage(res: Response, signal: AbortSignal, memoId: string): Promise<string> {
  // Bounded by `signal`: a body that stalls after its headers must not hang the turn. Null: the body could not be read.
  const aborted = new Promise<null>((resolve) => {
    if (signal.aborted) resolve(null);
    signal.addEventListener("abort", () => resolve(null), { once: true });
  });
  const text = await Promise.race([res.text().catch(() => null), aborted]);
  if (text !== null) {
    try {
      const parsed = ErrorEnvelope.safeParse(JSON.parse(text));
      if (parsed.success) return parsed.data.error.message;
    } catch {
      // not JSON: no envelope
    }
  }
  const code = text === null ? "body_unread" : "no_envelope";
  log("hermes.error_body", {
    memo_id: memoId,
    status: res.status,
    code,
    ...(text !== null && { body_chars: text.length }),
  });
  return code;
}

type RunUsage = z.infer<typeof RunCompleted>["usage"];

const tokensOf = (runUsage: RunUsage) =>
  runUsage
    ? {
        inputTokens: runUsage.input_tokens,
        outputTokens: runUsage.output_tokens,
        totalTokens: runUsage.total_tokens,
      }
    : undefined;

/** The usage a turn's closing frame reports; null or undefined when it reports none. */
function runUsageOf(frame: SseFrame): RunUsage {
  return RunCompleted.safeParse(parseData(frame)).data?.usage;
}

/** The message of an `error` frame; a frame that cannot be read is told by a code and its length, never its data. */
function errorFrameMessage(frame: SseFrame, memoId: string): string {
  try {
    const parsed = ErrorEvent.safeParse(JSON.parse(frame.data));
    if (parsed.success) return parsed.data.message;
  } catch {
    // not JSON: unreadable
  }
  log("hermes.error_frame", { memo_id: memoId, body_chars: frame.data.length });
  return "unreadable_frame";
}

/**
 * The session's running totals, or null when they cannot be read: best effort, bounded, never a failure of the turn. The
 * body is parsed, never logged.
 */
async function readSessionTotals(params: {
  doFetch: typeof fetch;
  baseUrl: string;
  sessionId: string;
  headers: Record<string, string>;
}): Promise<SessionTotals | null> {
  try {
    const res = await params.doFetch(
      new URL(`/api/sessions/${encodeURIComponent(params.sessionId)}`, params.baseUrl).toString(),
      {
        method: "GET",
        headers: params.headers,
        signal: AbortSignal.timeout(SESSION_READ_TIMEOUT_MS),
      },
    );
    if (res.status !== 200) return null;
    const parsed = SessionCounters.safeParse(await res.json());
    if (!parsed.success) return null;
    const { model, cache_read_tokens, cache_write_tokens, api_call_count, auxiliary_usage } =
      parsed.data.session;
    return {
      model: model ?? null,
      cacheReadTokens: cache_read_tokens ?? 0,
      cacheWriteTokens: cache_write_tokens ?? 0,
      apiCalls: api_call_count ?? 0,
      auxiliary: auxiliary_usage ?? null,
    };
  } catch {
    return null;
  }
}

/**
 * The session's totals after the turn, or null when they cannot be read or show no model call beyond `before` (the turn's share
 * would be zero): unknown, never zero.
 */
async function readTurnTotals(params: {
  doFetch: typeof fetch;
  baseUrl: string;
  sessionId: string;
  headers: Record<string, string>;
  before: SessionTotals | null;
}): Promise<SessionTotals | null> {
  const { before, ...read } = params;
  if (!before) return null;
  const totals = await readSessionTotals(read);
  return totals && totals.apiCalls > before.apiCalls ? totals : null;
}

interface AuxiliaryShare {
  costUsd: number;
  /** The models of auxiliary requests that have no rate: their tokens are not in `costUsd`. */
  unpricedModels: string[];
}

const auxiliaryKey = (row: AuxiliaryRow) =>
  JSON.stringify([row.task, row.model, row.billing_provider ?? ""]);

/** What the turn's auxiliary requests cost: each row's growth between the two reads, at its own model's rate. */
function auxiliaryShare(before: AuxiliaryRow[], after: AuxiliaryRow[]): AuxiliaryShare {
  const earlier = new Map(before.map((row) => [auxiliaryKey(row), row]));
  let costUsd = 0;
  const unpriced = new Set<string>();
  for (const row of after) {
    const was = earlier.get(auxiliaryKey(row));
    const grew = (
      field: "input_tokens" | "output_tokens" | "cache_read_tokens" | "cache_write_tokens",
    ) => Math.max(0, row[field] - (was?.[field] ?? 0));
    const uncached = grew("input_tokens");
    const cacheReadTokens = grew("cache_read_tokens");
    const cacheWriteTokens = grew("cache_write_tokens");
    const inputTokens = uncached + cacheReadTokens + cacheWriteTokens;
    const outputTokens = grew("output_tokens");
    if (inputTokens + outputTokens === 0) continue;
    const cost = estimateTurnCostUsd({
      model: row.model,
      tokens: { inputTokens, outputTokens, cacheReadTokens, cacheWriteTokens },
    });
    if (cost === undefined) unpriced.add(row.model);
    else costUsd += cost;
  }
  return { costUsd: roundUsd(costUsd), unpricedModels: [...unpriced] };
}

function parseData(frame: SseFrame): unknown {
  try {
    return JSON.parse(frame.data);
  } catch {
    throw new Error(`hermes sent invalid JSON in a ${frame.event} event`);
  }
}

interface TurnAccounting {
  /** The delivery's `usage`: the token totals, plus whatever else is known of the turn. */
  usage: Record<string, number | string> | undefined;
  /** Estimated from the price table; undefined when the turn has no tokens or its model has no rate. */
  costUsd: number | undefined;
  /** The model the turn ran on when it has tokens but no rate (logged, never silent). */
  unpricedModel: string | undefined;
  /** Null: the auxiliary rows of one of the two reads are missing, so `costUsd` holds the main loop alone. */
  auxiliary: AuxiliaryShare | null;
  spanAttributes: Record<string, number | string | boolean>;
}

/**
 * What a turn used and cost. The cache counts and the number of model calls come from `run.completed` when it carries them,
 * else from the growth of the session's totals over the turn (`before` to `after`; unknown when either read failed). Hermes
 * prices the turns it runs through the Claude gateway at 0, so the cost is an estimate from `memo/pricing.ts`. It holds the
 * main loop (`usage`) and the auxiliary requests the two reads show (`auxiliaryShare`), which `usage` does not count.
 */
function turnAccounting(params: {
  usage: { inputTokens: number; outputTokens: number; totalTokens: number } | undefined;
  runUsage: z.infer<typeof RunCompleted>["usage"];
  before: SessionTotals | null;
  after: SessionTotals | null;
}): TurnAccounting {
  const { usage, runUsage, before, after } = params;
  const grew = (field: "cacheReadTokens" | "cacheWriteTokens" | "apiCalls"): number | undefined =>
    before && after ? Math.max(0, after[field] - before[field]) : undefined;
  const cacheReadTokens = runUsage?.cache_read_tokens ?? grew("cacheReadTokens");
  const cacheWriteTokens = runUsage?.cache_write_tokens ?? grew("cacheWriteTokens");
  const apiCalls = runUsage?.api_calls ?? grew("apiCalls");
  const model = after?.model ?? undefined;

  const known = {
    ...(cacheReadTokens !== undefined && { cacheReadTokens }),
    ...(cacheWriteTokens !== undefined && { cacheWriteTokens }),
    ...(apiCalls !== undefined && { apiCalls }),
    ...(model !== undefined && { model }),
  };
  const mainCostUsd = usage
    ? estimateTurnCostUsd({ model, tokens: { ...usage, ...known } })
    : undefined;
  const auxiliary =
    before?.auxiliary && after?.auxiliary
      ? auxiliaryShare(before.auxiliary, after.auxiliary)
      : null;
  const costUsd =
    mainCostUsd === undefined ? undefined : roundUsd(mainCostUsd + (auxiliary?.costUsd ?? 0));
  return {
    usage: usage ? { ...usage, ...known } : undefined,
    costUsd,
    unpricedModel: usage && costUsd === undefined ? (model ?? "unknown") : undefined,
    auxiliary,
    spanAttributes: {
      ...(auxiliary && { auxiliary_cost_usd: auxiliary.costUsd }),
      ...(usage && { input_tokens: usage.inputTokens, output_tokens: usage.outputTokens }),
      ...(cacheReadTokens !== undefined && { cache_read_tokens: cacheReadTokens }),
      ...(cacheWriteTokens !== undefined && { cache_write_tokens: cacheWriteTokens }),
      ...(apiCalls !== undefined && { api_calls: apiCalls }),
      ...(model !== undefined && { model }),
      ...(costUsd !== undefined && { cost_usd: costUsd, cost_estimated: true }),
    },
  };
}

/** Says which auxiliary requests a turn's cost had to leave out, and why. */
function logAuxiliaryGaps(turn: TurnAccounting, fields: Record<string, string>) {
  if (turn.costUsd === undefined) return;
  if (turn.auxiliary === null) log("hermes.auxiliary_usage_unknown", fields);
  else if (turn.auxiliary.unpricedModels.length > 0) {
    log("hermes.auxiliary_unpriced", {
      ...fields,
      models: turn.auxiliary.unpricedModels.join(","),
    });
  }
}

/**
 * Delivers a transcript to Hermes: a fresh session named after the memo (or, with a `threadId`, a turn into that existing
 * session), one chat turn over the named-event SSE stream with `systemMessage(mode)` as the turn's system prompt, and the final
 * assistant text as the reply. The ```iris block is cut out of the reply (`parseIrisBlock`) and the names of the tools the
 * turn started (`tool.started` frames) are kept; both come back as `Delivery.meta`. The delivery names the thread (the session id, kind
 * `hermes` and title); `act` only persists it.
 */
export function createHermesDestination(opts: HermesDestinationOptions): Destination {
  const doFetch = opts.fetch ?? fetch;
  const idleMs = opts.idleMs ?? DEFAULT_IDLE_MS;
  const headers = {
    Authorization: `Bearer ${opts.token}`,
    "Content-Type": "application/json",
  };

  const running = new Map<string, RunningTurn>();

  const sessionUrl = (sessionId: string, path = "") =>
    new URL(`/api/sessions/${encodeURIComponent(sessionId)}${path}`, opts.baseUrl).toString();

  /**
   * Sends the warm-up message, reads the turn to its end (under the same idle limit as a memo's turn) and returns what it cost. The
   * session is read here, before it is deleted.
   */
  async function runWarmUpTurn(sessionId: string, signal: AbortSignal) {
    const idle = new AbortController();
    const timer = setTimeout(() => idle.abort(), idleMs);
    const res = await doFetch(sessionUrl(sessionId, "/chat/stream"), {
      method: "POST",
      headers,
      body: JSON.stringify({ message: WARM_UP_MESSAGE, system_message: systemMessage("call") }),
      signal: AbortSignal.any([signal, idle.signal]),
    }).finally(() => clearTimeout(timer));
    if (res.status !== 200 || !res.body) {
      await res.body?.cancel();
      throw new Error(`hermes warm-up turn failed: ${res.status}`);
    }
    let runUsage: RunUsage;
    let sawDone = false;
    for await (const frame of readSseFrames(res.body, { idleMs })) {
      if (frame.event === "error") throw new Error("hermes warm-up turn ended in an error");
      if (RUN_END_EVENTS.has(frame.event)) runUsage = runUsageOf(frame);
      if (frame.event === "done") {
        sawDone = true;
        break;
      }
    }
    if (!sawDone) throw new Error("hermes warm-up stream ended without done");
    // A new session: its totals are this turn's.
    const after = await readTurnTotals({
      doFetch,
      baseUrl: opts.baseUrl,
      sessionId,
      headers,
      before: NO_TURNS,
    });
    const turn = turnAccounting({
      usage: tokensOf(runUsage),
      runUsage,
      before: NO_TURNS,
      after,
    });
    logAuxiliaryGaps(turn, { session_id: sessionId });
    const { costUsd } = turn;
    return costUsd === undefined ? {} : { costUsd };
  }

  /** Not bound to the turn's signal: a turn given up still takes its session with it. */
  async function deleteWarmUpSession(sessionId: string) {
    const res = await doFetch(sessionUrl(sessionId), {
      method: "DELETE",
      headers,
      signal: AbortSignal.timeout(SESSION_TIMEOUT_MS),
    });
    await res.body?.cancel();
    if (!res.ok) throw new Error(`hermes warm-up session delete failed: ${res.status}`);
  }

  return {
    async models(): Promise<ModelCatalog> {
      const url = new URL("/api/model/options?include_unconfigured=false", opts.baseUrl);
      const res = await doFetch(url.toString(), {
        headers: { authorization: `Bearer ${opts.token}` },
        signal: AbortSignal.timeout(MODELS_TIMEOUT_MS),
      });
      if (!res.ok) throw new Error(`hermes model list failed: ${res.status}`);
      const { provider, providers } = ModelOptions.parse(await res.json());
      const models = providers.find((row) => row.slug === provider)?.models ?? [];
      if (models.length === 0) throw new Error("hermes lists no model for its provider");
      return { provider, models };
    },

    async warmUp(signal) {
      const sessionId = crypto.randomUUID();
      const res = await doFetch(new URL("/api/sessions", opts.baseUrl).toString(), {
        method: "POST",
        headers,
        body: JSON.stringify({ id: sessionId, source: SOURCE }),
        signal: AbortSignal.any([signal, AbortSignal.timeout(SESSION_TIMEOUT_MS)]),
      });
      await res.body?.cancel();
      if (res.status !== 201) throw new Error(`hermes warm-up session failed: ${res.status}`);
      try {
        return await runWarmUpTurn(sessionId, signal);
      } finally {
        // Its own failure is told apart and never hides the turn's.
        await deleteWarmUpSession(sessionId).catch((err: unknown) => {
          log("hermes.warm_up_session_left", { session_id: sessionId, error: String(err) });
        });
      }
    },

    async stop(memoId) {
      const live = running.get(memoId);
      if (!live?.runId) return "not_running";
      // Marked before the request: the interrupted reply can arrive before the answer does.
      const wasRequested = live.stopRequested;
      live.stopRequested = true;
      // A request that throws leaves the mark: Hermes may have taken it.
      const res = await doFetch(
        new URL(`/v1/runs/${encodeURIComponent(live.runId)}/stop`, opts.baseUrl).toString(),
        { method: "POST", headers, signal: AbortSignal.timeout(SESSION_TIMEOUT_MS) },
      );
      log("hermes.stop", { memo_id: memoId, status: res.status });
      if (res.ok) return "stopping";
      live.stopRequested = wasRequested;
      if (res.status === 404 || res.status === 409) return "not_running";
      throw new Error(`hermes stop failed: ${res.status}`);
    },

    async deliver({
      memoId,
      transcript,
      mode,
      threadId,
      model,
      switchModel,
      images = [],
      openSession = false,
      preface,
      onProgress,
    }): Promise<Delivery> {
      // A continuation talks into its thread's session; a fresh memo gets a session named after it, and so does a
      // conversation that began with posts, under its thread id.
      const sessionId = threadId ?? memoId;
      const attrs = { memo_id: memoId, downstream: "hermes" };

      // A session this call created has no earlier turns, so its totals at the end are this turn's.
      let created = false;
      const first = threadId === undefined || openSession;
      if (first) {
        created = await withSpan("hermes.create_session", attrs, async (span) => {
          const timeout = AbortSignal.timeout(SESSION_TIMEOUT_MS);
          const res = await doFetch(new URL("/api/sessions", opts.baseUrl).toString(), {
            method: "POST",
            headers,
            body: JSON.stringify({ id: sessionId, source: SOURCE }),
            signal: timeout,
          }).catch((err: unknown) => {
            throw fetchFailure(err);
          });
          span.setAttributes({ status: res.status });
          // 409 session_exists is fine: a retried memo reuses its session.
          if (res.status === 201) return true;
          if (res.status === 409) return false;
          throw httpFailure(
            `hermes session create failed: ${res.status} ${await failureMessage(res, timeout, memoId)}`,
            res.status,
          );
        });
      }

      // Another preset inside a running conversation: Hermes keeps the model the session started on and ignores the one a later
      // turn names, so the model is locked on the session first (`POST /api/sessions/:id/model`, read back from agent.log in the
      // live check of docs/server-design.md). The lock holds for the turns after it, which then send only their effort.
      if (switchModel === true && threadId !== undefined && model?.model !== undefined) {
        await withSpan("hermes.set_model", attrs, async (span) => {
          const timeout = AbortSignal.timeout(SESSION_TIMEOUT_MS);
          const res = await doFetch(
            new URL(
              `/api/sessions/${encodeURIComponent(sessionId)}/model`,
              opts.baseUrl,
            ).toString(),
            {
              method: "POST",
              headers,
              body: JSON.stringify({
                model: model.model,
                ...(model.provider !== undefined && { provider: model.provider }),
                ...effortOptions(model.effort),
              }),
              signal: timeout,
            },
          ).catch((err: unknown) => {
            throw fetchFailure(err);
          });
          span.setAttributes({ status: res.status });
          if (res.status === 200) return;
          throw httpFailure(
            `hermes model switch failed: ${res.status} ${await failureMessage(res, timeout, memoId)}`,
            res.status,
          );
        });
        log("hermes.model_switched", { memo_id: memoId, model: model.model });
      }

      const url = new URL(
        `/api/sessions/${encodeURIComponent(sessionId)}/chat/stream`,
        opts.baseUrl,
      ).toString();

      return withSpan("hermes.chat_stream", attrs, async (span) => {
        // The counters are the session's running totals: this turn's share is the difference to what they were before it.
        const before = created
          ? NO_TURNS
          : await readSessionTotals({ doFetch, baseUrl: opts.baseUrl, sessionId, headers });
        // Until the response headers arrive the same idle limit applies, via an abort.
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), idleMs);
        const sentAt = performance.now();
        const sinceSent = () => Math.round(performance.now() - sentAt);
        const res = await doFetch(url, {
          method: "POST",
          headers,
          body: JSON.stringify({
            message: chatMessage({
              memoId,
              transcript: preface === undefined ? transcript : `${preface}\n\n${transcript}`,
              images,
            }),
            system_message: systemMessage(mode),
            ...modelFields(model, first),
          }),
          signal: controller.signal,
        }).catch((err: unknown) => {
          clearTimeout(timer);
          if (controller.signal.aborted) {
            throw hangGuardFailure(`hermes did not respond within ${idleMs} ms`);
          }
          throw fetchFailure(err);
        });
        span.setAttributes({ status: res.status, headers_ms: sinceSent() });
        if (res.status !== 200 || !res.body) {
          // The abort guard stays armed through the error-body read, so a stalled body cannot hang the turn.
          const message = await failureMessage(res, controller.signal, memoId).finally(() =>
            clearTimeout(timer),
          );
          throw httpFailure(`hermes chat failed: ${res.status} ${message}`, res.status);
        }
        clearTimeout(timer);

        let reply: { content: string; interrupted: boolean } | null = null;
        let runUsage: RunUsage;
        let sawFrame = false;
        let sawToken = false;
        let sawDone = false;
        const toolNames: string[] = [];
        const tracker = createStepTracker({
          ...(opts.toolLabels && { rules: opts.toolLabels }),
          ...(opts.now && { now: opts.now }),
        });
        // A throwing callback must never break the delivery: logged once per turn.
        let progressFailed = false;
        const progress = (p: DeliveryProgress) => {
          if (!onProgress) return;
          try {
            onProgress(p);
          } catch (err) {
            if (progressFailed) return;
            progressFailed = true;
            log("hermes.progress_error", { memo_id: memoId, error: String(err) });
          }
        };

        const live: RunningTurn = { runId: null, text: "", stopRequested: false };
        running.set(memoId, live);
        try {
          for await (const frame of readSseFrames(res.body, { idleMs })) {
            live.runId ??= runIdOf(frame);
            // Set as it happens, so a turn that fails after a stall still shows how long Hermes took to answer.
            if (!sawFrame) {
              sawFrame = true;
              span.setAttributes({ first_frame_ms: sinceSent() });
            }
            if (frame.event === "assistant.completed") {
              const completed = AssistantCompleted.safeParse(parseData(frame));
              if (completed.success && !completed.data.partial) reply = completed.data;
            } else if (frame.event === "assistant.delta") {
              const delta = AssistantDelta.safeParse(parseData(frame));
              if (delta.success) {
                if (!sawToken && delta.data.delta !== "") {
                  sawToken = true;
                  span.setAttributes({ first_token_ms: sinceSent() });
                }
                live.text += delta.data.delta;
                progress({ type: "text", delta: delta.data.delta });
              }
            } else if (RUN_END_EVENTS.has(frame.event)) {
              runUsage = runUsageOf(frame) ?? runUsage;
            } else if (frame.event === "tool.started") {
              const started = ToolStarted.safeParse(parseData(frame));
              if (started.success) {
                const raw = started.data.tool_name;
                const action = actionOf(started.data);
                if (action !== null) toolNames.push(action);
                const step = tracker.start({
                  raw,
                  call:
                    action === null
                      ? null
                      : {
                          raw,
                          tool: action,
                          args: started.data.args,
                          preview: started.data.preview,
                        },
                });
                if (step)
                  progress({ type: "step", step, ...(READ_TOOLS.has(raw) && { reads: true }) });
              }
            } else if (frame.event === "tool.completed" || frame.event === "tool.failed") {
              const ended = ToolEnded.safeParse(parseData(frame));
              const step = ended.success
                ? tracker.end({ raw: ended.data.tool_name, failed: frame.event === "tool.failed" })
                : null;
              if (step) progress({ type: "step", step });
            } else if (frame.event === "assistant.commentary") {
              const said = Commentary.safeParse(parseData(frame));
              const step = said.success ? tracker.comment(said.data.text) : null;
              if (step) progress({ type: "step", step });
            } else if (frame.event === "error") {
              throw new Error(`hermes error: ${errorFrameMessage(frame, memoId)}`);
            } else if (frame.event === "done") {
              sawDone = true;
              break;
            }
          }
        } catch (err) {
          if (err instanceof SseIdleError) {
            throw hangGuardFailure(`hermes stream idle for ${idleMs} ms`, { cause: err });
          }
          throw err;
        } finally {
          running.delete(memoId);
        }

        if (!sawDone) throw new Error("hermes stream ended without done");
        // A turn he stopped ends interrupted, its `content` not what streamed (or with no final reply at all). One that
        // completed before the stop took hold is a normal reply.
        const stopped = live.stopRequested && (!reply || reply.interrupted || reply.content === "");
        if (!stopped && reply?.interrupted) throw new Error("hermes reply was interrupted");

        const after = await readTurnTotals({
          doFetch,
          baseUrl: opts.baseUrl,
          sessionId,
          headers,
          before,
        });
        const usage = tokensOf(runUsage);
        const turn = turnAccounting({ usage, runUsage, before, after });
        span.setAttributes(turn.spanAttributes);
        logAuxiliaryGaps(turn, { memo_id: memoId });
        if (after === null && usage) {
          // The cost needs the session's model: say the read is why there is none, not the price table.
          log("hermes.session_totals_unknown", {
            memo_id: memoId,
            // Which read left the counts unknown: the one before the turn failed, or the one after showed no new model call.
            failed_read: before ? "after" : "before",
          });
        } else if (turn.unpricedModel !== undefined) {
          log("hermes.cost_unpriced", { memo_id: memoId, model: turn.unpricedModel });
        }

        const parsed: IrisBlockResult = stopped
          ? { reply: visiblePrefix(live.text), meta: null }
          : parseIrisBlock(reply?.content ?? "");
        if (parsed.invalid !== undefined) {
          log("hermes.meta_invalid", { memo_id: memoId, reason: parsed.invalid });
        }
        const actions = normalizeActions(toolNames);
        const meta: DeliveryMeta = {
          kind: parsed.meta?.kind ?? null,
          headline: parsed.meta?.headline ?? null,
          actions,
          steps: tracker.steps(),
        };
        log("hermes.delivered", {
          memo_id: memoId,
          reply_chars: parsed.reply.length,
          images: images.length,
          image_bytes: images.reduce((sum, image) => sum + image.bytes.byteLength, 0),
          kind: meta.kind,
          actions: actions.length,
          steps: meta.steps.length,
          stopped,
        });
        return {
          ref: sessionId,
          replyText: parsed.reply,
          thread: { id: sessionId, kind: "hermes", title: threadTitle(transcript) },
          meta,
          ...(stopped && { stopped }),
          ...(turn.usage ? { usage: turn.usage } : {}),
          ...(turn.costUsd !== undefined ? { costUsd: turn.costUsd, costEstimated: true } : {}),
        };
      });
    },
  };
}
