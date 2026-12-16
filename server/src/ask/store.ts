import type { Ask, AskAnswer, AskOutcome, AskState, ClosedAskState } from "./ask.js";

/** Synchronous like MemoStore: the one adapter is bun:sqlite over the same database. */
export interface AskStore {
  /** Throws when `(caller, key)` or the id is taken; the service looks the key up first. */
  insert(ask: Ask): void;
  get(id: string): Ask | null;
  findByKey(params: { caller: string; key: string }): Ask | null;
  /** The ask of origin `reply` that belongs to the memo, whatever its state. */
  findByMemo(memoId: string): Ask | null;
  /** The open asks of origin `reply` in the conversation. */
  listOpenOfThread(threadId: string): Ask[];
  /** Open asks of origin `reply` whose memo is deleted or gone. */
  listOrphanedReplyAsks(): string[];
  /** Deletes the ask; false when it is unknown. */
  delete(id: string): boolean;
  /** Open asks first, by due time (none last), then by creation; every state, or the one given. */
  list(params: { state?: AskState | undefined }): Ask[];
  /** Closes an open ask; false when it is not open any more (another answer, a lapse or a withdraw came first). */
  close(params: { id: string; state: ClosedAskState; at: string; answer?: AskAnswer }): boolean;
  /** Replaces the outcome of a closed ask; false when it is open or unknown. */
  setOutcome(params: { id: string; outcome: AskOutcome }): boolean;
  /** Ids of open asks due at or before `at`. */
  listDue(at: string): string[];
  /** Deletes asks closed before `at`, a reply ask only once its memo is gone; the number deleted. */
  purgeClosedBefore(at: string): number;
}
