import { z } from "zod";
import { clipCodePoints, type Receiver } from "../memo/memo.js";
import type { FactoryChat } from "../ports/factory-chat.js";
import { fetchFailure, httpFailure, TransientError } from "../ports/transient.js";

const DEFAULT_TIMEOUT_MS = 30_000;
const TITLE_MAX = 200;
const REASON_MAX = 200;
const URL_MAX = 500;

const Said = z.object({
  thread: z.number().int().min(1),
  n: z.number().int().min(1),
  title: z.string().min(1),
  url: z.string().optional(),
});

const Refusal = z.object({ message: z.string() });

const target = (to: Receiver) =>
  "chat" in to ? { thread: to.chat } : { product: to.product, new: true };

export interface FactoryChatOptions {
  /** The factory server, loopback: `http://127.0.0.1:7793`. */
  url: string;
  /** The factory's caller token of Iris: it may say a memo into a chat and nothing else. */
  token: string;
  fetch?: typeof fetch;
  /** A hang guard over the request and its body; tests shorten it. */
  timeoutMs?: number;
}

/** The body as JSON, or undefined: a proxy's error page is no reason to lose the status. */
function parseJson(text: string): unknown {
  try {
    return JSON.parse(text);
  } catch {
    return undefined;
  }
}

/** `POST /v1/threads/say` of the factory. An error carries the factory's words or a status, never the token. */
export function createFactoryChat(opts: FactoryChatOptions): FactoryChat {
  const doFetch = opts.fetch ?? fetch;
  const base = opts.url.replace(/\/+$/, "");
  const timeoutMs = opts.timeoutMs ?? DEFAULT_TIMEOUT_MS;

  /** The status and body of the answer; every lost one is transient, since the same memo again stores one message. */
  const post = async (body: unknown) => {
    try {
      const res = await doFetch(`${base}/v1/threads/say`, {
        method: "POST",
        headers: { authorization: `Bearer ${opts.token}`, "content-type": "application/json" },
        body: JSON.stringify(body),
        redirect: "error",
        signal: AbortSignal.timeout(timeoutMs),
      });
      return { status: res.status, answer: parseJson(await res.text()) };
    } catch (err) {
      const failure = fetchFailure(err);
      if (failure instanceof TransientError) throw failure;
      throw new TransientError(`factory: ${String(failure)}`, "after_send", { cause: err });
    }
  };

  return {
    async say({ memoId, to }) {
      const { status, answer } = await post({ to: target(to), memo: memoId });
      if (status < 200 || status >= 300) {
        const refusal = Refusal.safeParse(answer);
        const reason = refusal.success ? clipCodePoints(refusal.data.message, REASON_MAX) : "";
        throw httpFailure(`factory ${status}${reason && `: ${reason}`}`, status);
      }
      const said = Said.safeParse(answer);
      if (!said.success) throw new TransientError("factory: unreadable answer", "after_send");
      const { thread, n, title, url } = said.data;
      const linked = url !== undefined && url.length <= URL_MAX && /^https?:\/\/\S+$/.test(url);
      return {
        number: thread,
        message: n,
        title: clipCodePoints(title, TITLE_MAX),
        ...(linked && { url }),
      };
    },
  };
}
