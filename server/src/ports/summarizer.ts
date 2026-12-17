import type { Summary } from "../memo/memo.js";

export interface Summarization {
  summary: Summary;
  usage?: unknown;
  costUsd?: number;
  /** The one of the offered `topics` the host named for the conversation, as the host wrote it; absent when none fits or none was offered. The caller matches it against its own names. */
  topic?: string;
}

export interface Summarizer {
  /** The notification text. `replyText` is null for a memo that never reached Hermes (mode `transcribe`). */
  summarize(params: {
    memoId: string;
    route: string;
    transcript: string;
    replyText: string | null;
    /** The names of the topics the conversation may be filed in; the host may name one of them in `topic`, never a new one. Omitted when the call should not suggest. */
    topics?: string[];
  }): Promise<Summarization>;
  /** One short sentence or two on what the speaker said or asked, in the transcript's language, at most `GIST_MAX` code points. */
  gist(params: { memoId: string; transcript: string }): Promise<string>;
}
