import type { ChatRef } from "../memo/memo.js";
import type { StagedReplyAssets } from "../memo/store.js";

/** A post as its sender gets it back: the message's id (a memo's) and the conversation it is in (a thread's id). */
export interface PostRef {
  id: string;
  conversationId: string;
  createdAt: string;
}

/**
 * Posts over the memo database: a post is a memo row (mode `hermes`, state `notified`, its body the reply) in a `hermes`
 * thread, plus a `posts` row with its sender. So it is listed, searched, filed, deleted and purged like any turn.
 */
export interface PostStore {
  /** The post `caller` made under `key`, with the hash of what it was made from. */
  findByKey(params: { caller: string; key: string }): { post: PostRef; hash: string } | null;
  /** The posts `caller` made at or after `since` (ISO) that are still stored. */
  countSince(params: { caller: string; since: string }): number;
  /**
   * One transaction, refused with `rate_limited` when the caller already has `limit.max` posts since `limit.since` (checked
   * here too: rendering a body takes long enough for parallel creates to pass an earlier count): the thread (that of the live memo
   * `replyTo` unless it is a transcript thread; else the standing one of `caller` and `conversation`, else a new one titled
   * `headline`; a `replyTo` that finds neither is `not_found`), the memo,
   * the post row and the reply assets of `staged`. A `key` already used writes nothing and answers that post.
   */
  create(params: {
    id: string;
    caller: string;
    key: string | null;
    hash: string;
    from: string;
    quiet: boolean;
    conversation: string | null;
    replyTo: string | null;
    chat: ChatRef | null;
    body: string;
    headline: string;
    sentence: string;
    staged: StagedReplyAssets | undefined;
    limit: { since: string; max: number };
  }): { post: PostRef; hash: string; created: boolean };
  /** Marks every post of the thread read; false when nothing was unread. */
  markRead(threadId: string): boolean;
}
