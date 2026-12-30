import { MemoError } from "../memo/errors.js";
import { memoEvent, type MemoEvents } from "../memo/events.js";
import type { Thread } from "../memo/memo.js";
import type { ReplyAssets } from "../memo/reply-assets.js";
import type { MemoStore } from "../memo/store.js";
import type { Clock } from "../ports/clock.js";
import type { Notifier } from "../ports/notifier.js";
import { log } from "../telemetry/log.js";
import {
  MAX_POSTS_PER_WINDOW,
  normalizePost,
  POST_WINDOW_MS,
  postHash,
  postTexts,
  rateLimited,
  type PostInput,
} from "./post.js";
import type { PostRef, PostStore } from "./store.js";

/** A post landed in a conversation or its read mark moved; `unread` is what stands now. */
export interface ThreadChange {
  threadId: string;
  unread: number;
}

export interface PostService {
  /**
   * Puts a post into a conversation: that of the memo `replyTo` names, else the standing one of the caller and `conversation`, else
   * a new one (`not_found` when `replyTo` names no usable memo and there is no `conversation`). Idempotent per caller
   * and `key` (another body under it is a `conflict`); `rate_limited` past the caller's posts per hour. A `push` post
   * alerts the owner's devices once; a failed push never fails the post.
   */
  create(params: {
    caller: string;
    key?: string | undefined;
    input: Parameters<typeof normalizePost>[0];
  }): Promise<{ post: PostRef; created: boolean }>;
  /** Sets the shared read mark of a conversation; `not_found` for an unknown one. */
  markRead(threadId: string): Thread;
  subscribe(listener: (change: ThreadChange) => void): () => void;
}

export function createPostService(deps: {
  store: PostStore;
  memos: Pick<MemoStore, "getMemo" | "getThread">;
  events: MemoEvents;
  clock: Clock;
  /** Renders and stores the body's fences like a reply's; absent, a post stays plain Markdown. */
  replyAssets?: Pick<ReplyAssets, "prepare"> | undefined;
  /** Absent, no push goes out. */
  notifier?: Pick<Notifier, "post"> | undefined;
  newId?: () => string;
}): PostService {
  const { store, memos, events, clock, replyAssets, notifier } = deps;
  const newId = deps.newId ?? (() => crypto.randomUUID());
  const listeners = new Set<(change: ThreadChange) => void>();

  const mustThread = (id: string): Thread => {
    const thread = memos.getThread(id);
    if (!thread) throw new MemoError("not_found", `thread ${id} not found`);
    return thread;
  };

  const changed = (threadId: string) => {
    const change = { threadId, unread: mustThread(threadId).unread };
    for (const listener of Array.from(listeners)) {
      try {
        listener(change);
      } catch (err) {
        log("post.listener_error", { thread_id: threadId, error: String(err) });
      }
    }
  };

  const assertSame = (found: { hash: string }, hash: string) => {
    if (found.hash !== hash) {
      throw new MemoError("conflict", "this key already holds another post");
    }
  };

  const announce = async (post: PostRef, input: PostInput) => {
    if (input.notify === "quiet" || !notifier) return;
    const { alert } = postTexts(input);
    await notifier.post({ postId: post.id, threadId: post.conversationId, ...alert });
  };

  return {
    async create({ caller, key, input: raw }) {
      const input = normalizePost(raw);
      const hash = postHash(input);
      const existing = key === undefined ? null : store.findByKey({ caller, key });
      if (existing) {
        assertSame(existing, hash);
        return { post: existing.post, created: false };
      }
      const since = new Date(clock.now().getTime() - POST_WINDOW_MS).toISOString();
      // Before the body is rendered; `store.create` checks again in its transaction.
      if (store.countSince({ caller, since }) >= MAX_POSTS_PER_WINDOW) throw rateLimited();
      const id = newId();
      const staged = await replyAssets?.prepare({ memoId: id, replyText: input.body });
      const { headline, sentence } = postTexts(input);
      let result;
      try {
        result = store.create({
          id,
          caller,
          key: key ?? null,
          hash,
          from: input.from,
          quiet: input.notify === "quiet",
          conversation: input.conversation,
          replyTo: input.replyTo,
          chat: input.chat,
          body: input.body,
          headline,
          sentence,
          staged,
          limit: { since, max: MAX_POSTS_PER_WINDOW },
        });
      } catch (err) {
        staged?.onSettled("discarded");
        throw err;
      }
      staged?.onSettled(result.created ? "committed" : "discarded");
      const { post } = result;
      if (!result.created) {
        assertSame(result, hash);
        return { post, created: false };
      }
      log("post.created", {
        memo_id: post.id,
        thread_id: post.conversationId,
        caller,
        body_bytes: Buffer.byteLength(input.body),
        notify: input.notify,
      });
      // Shipped apps refetch their lists on `memo.updated`, and the Mac banners a memo it sees finished there, so a quiet
      // post sends only `thread.updated`. A flag change: no `memo.done`, no Live Activity push.
      const memo = memos.getMemo(post.id);
      if (memo && !memo.quiet) {
        events.publish(memoEvent({ memo, step: null, clock, flagChange: true }));
      }
      changed(post.conversationId);
      await announce(post, input);
      return { post, created: true };
    },

    markRead(threadId) {
      mustThread(threadId);
      if (store.markRead(threadId)) changed(threadId);
      return mustThread(threadId);
    },

    subscribe(listener) {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
  };
}
