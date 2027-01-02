import type { ThreadMessage } from "../memo/memo.js";
import type { CallLanguage, CallReason, Exchange } from "./call.js";
import type { CallCostInput } from "./cost.js";
import type { CallTiming } from "./timing.js";

/** One call: the conversation it is in, how it began and, once it ended, how long it ran and why it stopped. */
export interface CallRecord {
  /** The call's id, which is also the id of its entry (a memo) in the conversation. */
  id: string;
  conversationId: string;
  device: string;
  language: CallLanguage;
  state: "live" | "ended";
  startedAt: string;
  endedAt: string | null;
  /** The call's length in seconds: the door's account, else the server's own clock. Null while it is live. */
  seconds: number | null;
  reason: CallReason | null;
}

/** A message of the call's own speech: what the caller said and what the voice model said. */
export interface CallMessage extends Exchange {
  createdAt: string;
}

/** The task a Hermes turn of the call carries: the exchanges that go in front of it. */
export interface CallTask {
  callId: string;
  preface: string | null;
}

/** Synchronous on purpose, like `MemoStore`: the one adapter is bun:sqlite. */
export interface CallStore {
  /**
   * Starts a call in one transaction: the call's entry in the conversation (a memo, kind `call`, with the call's id) and the call row.
   * `threadId` names the conversation the call continues (the service has checked it exists); without it a new conversation begins,
   * whose id is the call's.
   */
  begin(params: {
    id: string;
    device: string;
    language: CallLanguage;
    threadId: string | null;
    /** The title of the conversation a new call begins; ignored when it continues one. */
    title: string;
    headline: string;
    sessionId: string;
    /** A warm-up turn was sent for this call, whose cost `settleWarmUp` brings. */
    warmUp: boolean;
    at: string;
  }): CallRecord;
  get(id: string): CallRecord | null;
  /** The calls still live: at most one while this process runs, more only after a crash. */
  listLive(): { record: CallRecord; sessionId: string | null }[];
  addMessage(params: { callId: string } & Exchange & { at: string }): void;
  messages(callId: string): CallMessage[];
  /** The call speech of a conversation as thread messages (`memoId` is the call's id), oldest first. */
  threadMessages(threadId: string): ThreadMessage[];
  /** Ends a live call and sets its entry's headline; null when the call is unknown or already ended (nothing is written). */
  end(params: {
    id: string;
    at: string;
    reason: CallReason;
    seconds: number;
    costUsd: number | null;
    headline: string;
    timing: CallTiming | null;
  }): CallRecord | null;
  /** The ended calls whose headline is still to be made, oldest first. */
  titlePending(): string[];
  /**
   * Gives an ended call its headline: its entry's and, when the call began the conversation, the conversation's title; the call no
   * longer waits. Returns the live memos whose wire form changed (the entry, and the conversation's newest, which carries its title).
   */
  setTitle(params: { id: string; headline: string; at: string }): string[];
  /** No headline will be made for the call. */
  titleDone(id: string): void;
  /** The figures the call recorded when it ended; null when it has none. */
  timing(callId: string): CallTiming | null;
  /** What the call's cost is derived from; its Hermes turns oldest first. */
  costs(callId: string): CallCostInput;
  /** The call's warm-up turn ended; null: what it cost is not known. */
  settleWarmUp(callId: string, costUsd: number | null): void;
  addTask(params: { memoId: string; callId: string; preface: string | null; at: string }): void;
  taskOf(memoId: string): CallTask | null;
}
