import type { Receiver } from "../memo/memo.js";

/** The line of a factory chat a memo was stored as; `url` is its page in the Console, absent when the factory has no address. */
export interface ChatDelivery {
  number: number;
  message: number;
  title: string;
  url?: string;
}

/** Iris's one write to the software factory: a memo of the owner, put into one of its chats. */
export interface FactoryChat {
  /**
   * Names the memo and the receiver, never its words: the factory reads the memo from Iris and cuts them itself. The same memo twice
   * is one message. Throws a `TransientError` when the factory did not answer or answered 5xx, and a plain error with the
   * factory's words when it refused.
   */
  say(params: { memoId: string; to: Receiver }): Promise<ChatDelivery>;
}
