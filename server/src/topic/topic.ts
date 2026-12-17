import { MemoError } from "../memo/errors.js";

/** At most this many topics; a 41st is a conflict. */
export const MAX_TOPICS = 40;

/** A name is 1 to this many code points once trimmed. */
export const NAME_MAX = 40;

/** What a topic created without an emoji shows. */
export const DEFAULT_EMOJI = "📁";

/** Order values stay within this range, so a client's sort key never overflows a column. */
export const ORDER_MAX = 1_000_000;

export interface Topic {
  id: string;
  name: string;
  emoji: string;
  /** Sort key, ascending; ties by creation. */
  order: number;
  createdAt: string;
  updatedAt: string;
}

/** A topic as the list shows it: how many conversations it holds and when the newest memo of any of them was created. */
export interface TopicView extends Topic {
  /** Conversations (threads, or a memo with none) with a live memo in the topic. */
  count: number;
  lastActivityAt: string | null;
}

const codePoints = (text: string) => Array.from(text).length;

/** The name trimmed and its inner whitespace collapsed; 400 unless it is 1 to `NAME_MAX` code points. */
export function normalizeName(raw: string): string {
  const name = raw.replace(/\s+/g, " ").trim();
  if (name === "" || codePoints(name) > NAME_MAX) {
    throw new MemoError("bad_request", `name must be 1 to ${NAME_MAX} characters`);
  }
  return name;
}

const graphemes = new Intl.Segmenter(undefined, { granularity: "grapheme" });

/** One emoji (a single grapheme, a flag or a ZWJ sequence included); 400 otherwise. */
export function normalizeEmoji(raw: string): string {
  const emoji = raw.trim();
  const single = emoji !== "" && Array.from(graphemes.segment(emoji)).length === 1;
  if (!single || !/\p{Extended_Pictographic}|\p{Regional_Indicator}/u.test(emoji)) {
    throw new MemoError("bad_request", "emoji must be a single emoji");
  }
  return emoji;
}

/** Two names are the same topic when they differ only in case or spacing: the suggestion picks by name, so a name must be one thing. */
export const nameKey = (name: string) => name.toLocaleLowerCase();
