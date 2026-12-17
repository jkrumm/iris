import type { Topic, TopicView } from "./topic.js";

/**
 * Topics over the memo database. A memo's `topicId` is a column of the memo, kept equal on every memo of its thread (live or
 * deleted), so the thread-wide operations here write the memos too. Synchronous, like the memo store.
 */
export interface TopicStore {
  /** By `order`, then creation; each with its conversation count and the newest `createdAt` of its live memos. */
  list(): TopicView[];
  get(id: string): Topic | null;
  /** One past the highest order, 0 for the first topic. */
  nextOrder(): number;
  insert(topic: Topic): void;
  /** Replaces name, emoji, order and `updatedAt`; false when unknown. */
  update(topic: Topic): boolean;
  /**
   * Deletes the topic and frees its conversations (every memo filed in it leaves it at `at`, which starts their retention grace); a
   * suggestion of it is withdrawn. No memo is deleted. False when unknown.
   */
  delete(params: { id: string; at: string }): boolean;
  /**
   * Files the memo's whole conversation in the topic (the memo's thread, or the memo alone without one), replacing any other topic and
   * answering a pending suggestion. False when the memo is unknown or deleted.
   */
  file(params: { memoId: string; topicId: string; at: string }): boolean;
  /**
   * Takes the memo's conversation out of `topicId` (`released`, stamped `at` for the retention grace), else turns down a pending
   * suggestion of it (`dismissed`: it never comes back for the conversation), else nothing (`none`). Null when the memo is unknown or deleted.
   */
  remove(params: {
    memoId: string;
    topicId: string;
    at: string;
  }): "released" | "dismissed" | "none" | null;
  /**
   * Whether the memo may be suggested a topic: live, the first turn of its conversation, in no topic, nothing suggested yet and no
   * suggestion turned down.
   */
  suggestable(memoId: string): boolean;
  /** Records the suggestion on the memo's whole conversation when `suggestable` still holds and the topic exists; false otherwise. */
  suggest(params: { memoId: string; topicId: string }): boolean;
}
