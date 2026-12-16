import type { Pin, PinRequest } from "./pin.js";

/** Synchronous like AskStore: the one adapter is bun:sqlite over the same database. */
export interface PinStore {
  get(key: string): Pin | null;
  /** In order of first creation: a key deleted and put again counts as new. */
  list(): Pin[];
  count(): number;
  insert(pin: Pin): void;
  /** Replaces the request of a stored pin; `updatedAt` and `checkedAt` both become `at`. */
  replace(params: { key: string; request: PinRequest; at: string }): void;
  /** Moves `checkedAt` only. */
  touch(params: { key: string; at: string }): void;
  /** False when no pin has that key. */
  delete(key: string): boolean;
}
