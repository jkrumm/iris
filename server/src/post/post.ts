import { createHash } from "node:crypto";
import { MemoError } from "../memo/errors.js";
import { clipCodePoints, DETAIL_MAX, HEADLINE_MAX, type ChatRef, type Memo } from "../memo/memo.js";
import { detectLanguage, markdownToSpeech } from "../memo/speech-text.js";

// The generic Post offering: a message an agent puts into a conversation with the owner. It knows a sender's shown name, a
// title, a Markdown body and a conversation key, never a sender: no sender-specific field or branch goes in here.

const MAX_POST_BODY_BYTES = 64 * 1024;
/** Posts one token may make within `POST_WINDOW_MS`. */
export const MAX_POSTS_PER_WINDOW = 60;
export const POST_WINDOW_MS = 60 * 60 * 1000;
export const POST_NOTIFY = ["push", "quiet"] as const;
export type PostNotify = (typeof POST_NOTIFY)[number];

/** What a sender asked to post, as `normalizePost` accepted it. */
export interface PostInput {
  from: string;
  title: string | null;
  /** Markdown, with the fences a reply may carry; stored as sent. */
  body: string;
  /** The sender's key of a standing conversation; null opens a new one. */
  conversation: string | null;
  notify: PostNotify;
  /** The memo this post answers: it lands in that memo's conversation. Null: no memo named. */
  replyTo: string | null;
  /** The chat line elsewhere the post came from; stored and shown on the memo. */
  chat: ChatRef | null;
}

export function normalizePost(input: {
  from: string;
  title?: string | undefined;
  body: string;
  conversation?: string | undefined;
  notify?: PostNotify | undefined;
  replyTo?: string | undefined;
  chat?: ChatRef | undefined;
}): PostInput {
  const from = input.from.trim();
  if (from === "") throw new MemoError("bad_request", "from must not be blank");
  if (input.body.trim() === "") throw new MemoError("bad_request", "body must not be blank");
  if (Buffer.byteLength(input.body) > MAX_POST_BODY_BYTES) {
    throw new MemoError(
      "too_large",
      `body is over ${MAX_POST_BODY_BYTES / 1024} KiB: send a shorter post`,
      { maxBytes: MAX_POST_BODY_BYTES },
    );
  }
  return {
    from,
    title: input.title?.replace(/\s+/g, " ").trim() || null,
    body: input.body,
    conversation: input.conversation ?? null,
    notify: input.notify ?? "push",
    replyTo: input.replyTo ?? null,
    chat: input.chat ? normalizeChat(input.chat) : null,
  };
}

/** The keys in one order, so a replay hashes the same however the sender wrote them. */
function normalizeChat({ number, message, title, url }: ChatRef): ChatRef {
  const clean = title.replace(/\s+/g, " ").trim();
  if (clean === "") throw new MemoError("bad_request", "chat.title must not be blank");
  return { number, message, title: clean, url };
}

/**
 * What tells a replay of a key from another body under it. `replyTo` and `chat` count only when present, so a key stored before they
 * existed still replays.
 */
export const postHash = (input: PostInput): string =>
  createHash("sha256")
    .update(
      JSON.stringify([
        input.from,
        input.title,
        input.body,
        input.conversation,
        input.notify,
        ...(input.replyTo === null ? [] : [{ replyTo: input.replyTo }]),
        ...(input.chat === null ? [] : [{ chat: input.chat }]),
      ]),
    )
    .digest("hex");

/** The refusal of a post past the hour's limit. */
export const rateLimited = () =>
  new MemoError(
    "rate_limited",
    `at most ${MAX_POSTS_PER_WINDOW} posts an hour per token: send later or fewer`,
  );

/**
 * The plain texts of a post: `headline` (its title, else the body's first line; what titles a new conversation), `sentence` (the
 * body's first sentence) and the push's `title` and `body`. Fences and tables are one-line summaries, as when read aloud.
 */
export function postTexts(input: PostInput) {
  const clean = markdownToSpeech(input.body, detectLanguage(input.body));
  const firstLine =
    clean
      .split("\n")
      .find((line) => line.trim() !== "")
      ?.trim() ?? "";
  const headline = clipCodePoints(input.title ?? (firstLine || input.from), HEADLINE_MAX);
  const sentence = clipCodePoints(
    /^.*?[.!?…](?=\s|$)/.exec(firstLine)?.[0] ?? firstLine,
    DETAIL_MAX,
  );
  return {
    headline,
    sentence,
    alert: { title: input.title ?? input.from, body: sentence || headline },
  };
}

/** The fixed heading the posts stand under in the owner's answering turn. */
export const POSTS_HEADING = "## Posts in this conversation";
const ANSWER_HEADING = "## The owner's message";
/** The newest posts up to this many bytes go along; older ones are only counted. */
const MAX_PREFACE_BYTES = 2 * MAX_POST_BODY_BYTES;

/** A post the owner's turn carries to Hermes, which has not seen it. */
export type PriorPost = Pick<Memo, "from" | "createdAt" | "replyText">;

/** What goes in front of the owner's message: the posts he answers, oldest first (sender, time, body with its fences as text). */
export function postsPreface(posts: readonly PriorPost[]): string {
  const blocks: string[] = [];
  let bytes = 0;
  for (const post of posts.toReversed()) {
    const block = `### ${post.from}, ${post.createdAt}\n\n${post.replyText ?? ""}`;
    bytes += Buffer.byteLength(block);
    if (bytes > MAX_PREFACE_BYTES && blocks.length > 0) break;
    blocks.unshift(block);
  }
  const left = posts.length - blocks.length;
  if (left > 0) blocks.unshift(`(${left} older posts are left out.)`);
  return [
    POSTS_HEADING,
    "Agents sent the owner these messages. His message below answers them.",
    ...blocks,
    ANSWER_HEADING,
  ].join("\n\n");
}

/**
 * What the turn of `memo` needs from its conversation (`turns`, its live memos oldest first): the posts Hermes has not seen
 * (those since the newest earlier answered turn, all of them before the first), and whether the session may not exist yet
 * (a conversation with posts in which no other turn was ever answered).
 */
export function turnContext(params: {
  memoId: string;
  turns: readonly Memo[];
  /** Turns Hermes has answered whose reply is not committed yet: the next one queues behind them, not behind the commit. */
  delivered?: ReadonlySet<string>;
}) {
  const { memoId, turns, delivered } = params;
  const at = turns.findIndex((turn) => turn.id === memoId);
  const earlier = turns.slice(0, at === -1 ? turns.length : at);
  const answered = (turn: Memo) =>
    turn.from === null && (turn.replyText !== null || delivered?.has(turn.id) === true);
  const since = earlier.findLastIndex(answered) + 1;
  return {
    posts: earlier.slice(since).filter((turn) => turn.from !== null),
    // A post, a call's entry and an opening turn that failed stand in a conversation Hermes may not have seen: its session
    // may not exist yet.
    openSession:
      turns.some((turn) => turn.id !== memoId || turn.from !== null || turn.kind === "call") &&
      !turns.some((turn) => turn.id !== memoId && answered(turn)),
  };
}
