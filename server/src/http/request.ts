import { MemoError } from "../memo/errors.js";

const DEFAULT_WAIT_SECONDS = 0;
const MAX_WAIT_SECONDS = 600;

/** A long poll's `wait` query, in seconds: 0..600, default 0. */
export const clampWait = (wait: number | undefined) =>
  Math.min(Math.max(wait ?? DEFAULT_WAIT_SECONDS, 0), MAX_WAIT_SECONDS);

/**
 * Runs a long poll's wait on a signal that aborts with the request or with the server's drain, whichever comes first. The
 * listeners come off after the poll, so the process signal does not collect one per request.
 */
export async function untilDrained<T>(
  signals: { request: AbortSignal; closing: AbortSignal | undefined },
  wait: (signal: AbortSignal) => Promise<T>,
): Promise<T> {
  const { request, closing } = signals;
  const controller = new AbortController();
  const abort = () => controller.abort();
  if (request.aborted || closing?.aborted) abort();
  request.addEventListener("abort", abort, { once: true });
  closing?.addEventListener("abort", abort, { once: true });
  try {
    return await wait(controller.signal);
  } finally {
    request.removeEventListener("abort", abort);
    closing?.removeEventListener("abort", abort);
  }
}

/**
 * Parses a JSON body and refuses keys outside `allowed` (400). Elysia drops unknown body keys before it validates, so
 * a typo like `{"dnoe": true}` would pass as an empty change; this runs first and sees the raw object.
 */
export const strictJson =
  (allowed: readonly string[]) =>
  async ({ request }: { request: Request }): Promise<unknown> => {
    const body: unknown = await request.json().catch(() => {
      throw new MemoError("bad_request", "body must be JSON");
    });
    if (typeof body === "object" && body !== null && !Array.isArray(body)) {
      const unknown = Object.keys(body).filter((key) => !allowed.includes(key));
      if (unknown.length > 0) {
        throw new MemoError(
          "bad_request",
          `unknown ${unknown.length > 1 ? "keys" : "key"}: ${unknown.join(", ")}`,
        );
      }
    }
    return body;
  };
