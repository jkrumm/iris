import type { Ask, AskAnswer, AskOutcome, AskState, ClosedAskState } from "./ask.js";

/** Synchronous like MemoStore: the one adapter is bun:sqlite over the same database. */
export interface AskStore {
  /** Throws when `(caller, key)` or the id is taken; the service looks the key up first. */
  insert(ask: Ask): void;
  get(id: string): Ask | null;
  findByKey(params: { caller: string; key: string }): Ask | null;
  /** Open asks first, by due time (none last), then by creation; every state, or the one given. */
  list(params: { state?: AskState | undefined }): Ask[];
  /** Closes an open ask; false when it is not open any more (another answer, a lapse or a withdraw came first). */
  close(params: { id: string; state: ClosedAskState; at: string; answer?: AskAnswer }): boolean;
  /** Replaces the outcome of a closed ask; false when it is open or unknown. */
  setOutcome(params: { id: string; outcome: AskOutcome }): boolean;
  /** Ids of open asks due at or before `at`. */
  listDue(at: string): string[];
  /** Deletes asks closed before `at`; the number deleted. */
  purgeClosedBefore(at: string): number;
}
