import { createHash } from "node:crypto";
import { z } from "zod";
import {
  ASK_TEXT_MODES,
  MAX_ASK_OPTIONS,
  normalizeAsk,
  type Ask,
  type AskInput,
} from "../ask/ask.js";
import type { AskService } from "../ask/service.js";
import { log } from "../telemetry/log.js";
import { MemoError } from "./errors.js";
import { extractFences, type Fence } from "./fences.js";
import type { MemoService } from "./service.js";
import type { MemoStore } from "./store.js";

// A question Hermes puts in a reply as one top-level ```iris-ask fence becomes an Ask that belongs to that memo and its conversation. The
// fence body is JSON in the shape of POST /v1/asks without `key`, `from`, `attachment`, `fallback`, `expiresAt` and `url`: what a reply
// cannot know or must not promise stays out. The answer is the next turn of the conversation, so Hermes needs no new interface.

export const REPLY_ASK_LANG = "iris-ask";

/** The shown name of the sender of a reply ask. */
const ASSISTANT_NAME = "Hermes";

/** The token name a reply ask is created under; its key is `memo:<id>`. */
const CALLER = "reply";

/** Raw fence body, in UTF-8 bytes: the schema caps leave room for 5 options, a context and a question far below this. */
const MAX_ASK_FENCE_BYTES = 16 * 1024;

/** The caps of `CreateAskBody` (`http/schemas.ts`), strict: a key the contract does not carry is a fault, not ignored. */
const AskFence = z.strictObject({
  question: z.string().min(1).max(160),
  context: z.string().min(1).max(4000).optional(),
  options: z
    .array(
      z.strictObject({
        id: z
          .string()
          .min(1)
          .max(40)
          .regex(/^[A-Za-z0-9._-]+$/),
        label: z.string().min(1).max(40),
        detail: z.string().min(1).max(140).optional(),
        recommended: z.boolean().optional(),
        destructive: z.boolean().optional(),
      }),
    )
    .max(MAX_ASK_OPTIONS)
    .optional(),
  text: z.enum(ASK_TEXT_MODES).optional(),
});

type InvalidReason = "bad_info" | "too_large" | "bad_json" | "bad_spec" | "bad_ask";

type Outcome =
  | { ok: true; input: AskInput }
  | { ok: false; reason: InvalidReason; issues?: { path: string; code: string }[] };

const encoder = new TextEncoder();

/** One `iris-ask` fence's validation alone, without logging: the ask it holds, or why it is none. */
export function readAskFence(fence: Pick<Fence, "info" | "source">): Outcome {
  if (fence.info !== "") return { ok: false, reason: "bad_info" };
  if (encoder.encode(fence.source).byteLength > MAX_ASK_FENCE_BYTES) {
    return { ok: false, reason: "too_large" };
  }
  let json: unknown;
  try {
    json = JSON.parse(fence.source);
  } catch {
    return { ok: false, reason: "bad_json" };
  }
  const parsed = AskFence.safeParse(json);
  if (!parsed.success) {
    // Paths and codes only: zod messages can echo the offending value.
    const issues = parsed.error.issues
      .slice(0, 10)
      .map((issue) => ({ path: issue.path.join("."), code: issue.code }));
    return { ok: false, reason: "bad_spec", issues };
  }
  const input: AskInput = { from: ASSISTANT_NAME, ...parsed.data };
  try {
    normalizeAsk(input);
  } catch (err) {
    // The rules of an ask (a question ending in "?", two to five options, no twice used id or label): the refusal names option labels, so it is not logged.
    if (err instanceof MemoError) return { ok: false, reason: "bad_ask" };
    throw err;
  }
  return { ok: true, input };
}

/**
 * The ask of a reply: its first top-level `iris-ask` fence when valid. An invalid one, and every one after the first, stays a code
 * block (`reply.ask_invalid`). Null when the reply holds none. Pure apart from logging.
 */
export function extractReplyAsk(params: { memoId: string; replyText: string }): AskInput | null {
  const { memoId, replyText } = params;
  const fences = extractFences(replyText).filter((fence) => fence.lang === REPLY_ASK_LANG);
  for (const index of fences.keys()) {
    if (index > 0) log("reply.ask_invalid", { memo_id: memoId, index, reason: "second" });
  }
  const first = fences[0];
  if (!first) return null;
  const outcome = readAskFence(first);
  if (outcome.ok) return outcome.input;
  log("reply.ask_invalid", {
    memo_id: memoId,
    index: 0,
    reason: outcome.reason,
    ...(outcome.issues && { issues: outcome.issues }),
  });
  return null;
}

/**
 * The id of the memo an answer to the ask creates: derived from the ask, so an answer sent twice is one turn. UUID-shaped, as every
 * memo id is.
 */
export function answerMemoId(askId: string): string {
  const hex = createHash("sha256").update(`iris-ask-answer:${askId}`).digest("hex");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-4${hex.slice(13, 16)}-8${hex.slice(17, 20)}-${hex.slice(20, 32)}`;
}

export interface ReplyAsks {
  /**
   * The reply of `memoId` just committed: its ask is created (any ask the memo held before is discarded first), or none when the
   * reply holds no valid fence or the memo is no longer the newest turn of its conversation. Never throws.
   */
  sync(params: { memoId: string; replyText: string }): void;
  /** The memo's reply is gone (a retry from `act`): its ask goes with it. Never throws. */
  drop(memoId: string): void;
  /**
   * A new turn of the conversation exists (a typed one when created, a spoken one when its take is complete): every open reply
   * ask of it is withdrawn, the one the turn answers excepted, and one of a memo after it (asked during the take). Never throws.
   */
  onTurn(params: { threadId: string; memoId: string }): void;
  /** The memo is deleted: its open ask is withdrawn. Never throws. */
  withdraw(memoId: string): void;
  /** The memo's reply ask while it is open, with the badge a push for it carries; null otherwise. */
  pending(memoId: string): { ask: Ask; badge: number } | null;
  /** Makes answering a reply ask create the next turn of its conversation through `memos`. */
  answerWith(memos: Pick<MemoService, "createTextMemo">): void;
}

export function createReplyAsks(deps: {
  asks: AskService;
  store: Pick<MemoStore, "getMemo" | "listThreadMemos">;
}): ReplyAsks {
  const { asks, store } = deps;

  return {
    sync({ memoId, replyText }) {
      try {
        const existing = asks.forMemo(memoId);
        if (existing) asks.discard(existing.id);
        const memo = store.getMemo(memoId);
        // A post asks nothing: its `iris-ask` fence stays a code block (an agent asks with `POST /asks`).
        if (!memo || memo.deletedAt !== null || memo.from !== null) return;
        const input = extractReplyAsk({ memoId, replyText });
        if (!input) return;
        const { threadId } = memo;
        if (threadId === null) {
          log("reply.ask_skipped", { memo_id: memoId, reason: "no_thread" });
          return;
        }
        // A reply that is not the conversation's last turn was answered or overtaken already: there is nothing to ask into.
        // A post that landed since is no turn of the owner's, and neither is a take still being recorded or thrown away, or a memo
        // he sent to a factory chat instead.
        const newest = store
          .listThreadMemos(threadId)
          .findLast((turn) => turn.from === null && turn.to === null && turn.state !== "receiving");
        if (newest?.id !== memoId) {
          log("reply.ask_skipped", { memo_id: memoId, reason: "not_newest" });
          return;
        }
        asks.create({ caller: CALLER, key: `memo:${memoId}`, input, link: { memoId, threadId } });
      } catch (err) {
        log("reply.ask_failed", { memo_id: memoId, error: String(err) });
      }
    },

    drop(memoId) {
      try {
        const existing = asks.forMemo(memoId);
        if (existing) asks.discard(existing.id);
      } catch (err) {
        log("reply.ask_failed", { memo_id: memoId, error: String(err) });
      }
    },

    onTurn({ threadId, memoId }) {
      try {
        const turns = store.listThreadMemos(threadId).map((turn) => turn.id);
        const at = turns.indexOf(memoId);
        for (const ask of asks.openInThread(threadId)) {
          if (answerMemoId(ask.id) === memoId) continue;
          if (ask.link && turns.indexOf(ask.link.memoId) > at) continue;
          asks.withdraw({ id: ask.id, caller: CALLER });
        }
      } catch (err) {
        log("reply.ask_failed", { memo_id: memoId, error: String(err) });
      }
    },

    withdraw(memoId) {
      try {
        const existing = asks.forMemo(memoId);
        if (existing) asks.withdraw({ id: existing.id, caller: CALLER });
      } catch (err) {
        log("reply.ask_failed", { memo_id: memoId, error: String(err) });
      }
    },

    pending(memoId) {
      const ask = asks.forMemo(memoId);
      if (!ask || ask.state !== "open") return null;
      return { ask, badge: asks.list({ state: "open" }).length };
    },

    answerWith(memos) {
      asks.onReplyAnswer(({ ask, option, text, device }) => {
        if (!ask.link) throw new MemoError("bad_state", `ask ${ask.id} belongs to no conversation`);
        memos.createTextMemo({
          id: answerMemoId(ask.id),
          mode: "auto",
          device,
          // From the ask, so a replay of the same answer is the same body (`createTextMemo` refuses another `startedAt` as a conflict).
          startedAt: ask.createdAt,
          text: [option?.label, text]
            .filter((part) => part !== null && part !== undefined)
            .join("\n"),
          threadId: ask.link.threadId,
        });
      });
    },
  };
}
