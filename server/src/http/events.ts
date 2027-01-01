import { Elysia } from "elysia";
import type { AskService } from "../ask/service.js";
import type { CallService } from "../call/service.js";
import type { PinService } from "../pin/service.js";
import type { PostService } from "../post/service.js";
import { isResultReady } from "../memo/memo.js";
import type { ReplyProgress } from "../memo/progress.js";
import type { MemoService } from "../memo/service.js";
import { log } from "../telemetry/log.js";
import type { deviceAuth } from "./auth.js";
import { activityJson, callEventJson, deltaJson, eventJson } from "./serialize.js";

const DEFAULT_KEEPALIVE_MS = 15_000;

const noop = (_reason?: string) => {};

/**
 * `GET /events`: one `memo.updated` event per MemoEvent, followed by `memo.done` when the new
 * state is result-ready, plus a keepalive comment. While `act` runs, the progress bus adds `memo.delta`
 * (the reply text so far, in coalesced pieces with `attempt` and `seq`) and `memo.activity` (a tool Hermes started). `ask.updated`
 * `{id, state}` says an ask was created, closed or got an outcome; `pin.updated` `{key}` that a pin was created, replaced or deleted.
 * `thread.updated` `{id, unread}` says a post landed in a conversation or its read mark moved. `call.updated` `{id, state, reason, activity, tasks}` says a
 * live call started, said something, got a progress line from Hermes (`activity`), took or finished a request (`tasks` open) or ended.
 * There is no replay: a reconnecting client refetches the list (and a memo's `partialReply`). Unsubscribe and timer cleanup run exactly
 * once, whether the client cancels the stream or the request aborts.
 *
 * Telemetry: the stream's span is `requestSpan`'s, one span from the request to the close. `sse.opened` and `sse.closed` are log
 * lines with `open_streams` (open now), `reconnect` (the device has opened a stream before in this process) and, on close,
 * `close_reason`. The device name only keys that in-memory memory of reconnects, it is never an attribute.
 */
export function eventRoutes(params: {
  memos: MemoService;
  auth: ReturnType<typeof deviceAuth>;
  progress?: ReplyProgress | undefined;
  asks?: AskService | undefined;
  pins?: PinService | undefined;
  posts?: PostService | undefined;
  calls?: CallService | undefined;
  keepaliveMs?: number | undefined;
  /** Aborted when the server drains: every open stream ends and the client reconnects. */
  closing?: AbortSignal | undefined;
}) {
  const {
    memos,
    auth,
    progress,
    asks,
    pins,
    posts,
    calls,
    closing,
    keepaliveMs = DEFAULT_KEEPALIVE_MS,
  } = params;
  const encoder = new TextEncoder();
  let openStreams = 0;
  const devicesSeen = new Set<string>();

  return new Elysia().use(auth).get("/events", ({ request, server, device }) => {
    // SSE is idle by design; the keepalive, not Bun's idle timeout, decides when it is dead.
    server?.timeout(request, 0);
    let cleanup: (reason?: string) => void = noop;
    const key = device;
    const reconnect = devicesSeen.has(key);
    devicesSeen.add(key);
    openStreams++;
    log("sse.opened", { open_streams: openStreams, reconnect });

    const body = new ReadableStream<Uint8Array>({
      start(controller) {
        let closed = false;
        const send = (chunk: string) => {
          if (closed) return;
          try {
            controller.enqueue(encoder.encode(chunk));
          } catch {
            cleanup("write_failed");
          }
        };
        const unsubscribe = memos.subscribe((event) => {
          const data = JSON.stringify(eventJson(event));
          send(`event: memo.updated\ndata: ${data}\n\n`);
          if (isResultReady(event.state) && !event.flagChange)
            send(`event: memo.done\ndata: ${data}\n\n`);
        });
        const unsubscribeProgress = progress?.subscribe((event) => {
          if (event.type === "delta") {
            send(`event: memo.delta\ndata: ${JSON.stringify(deltaJson(event))}\n\n`);
          } else {
            send(`event: memo.activity\ndata: ${JSON.stringify(activityJson(event))}\n\n`);
          }
        });
        const unsubscribeAsks = asks?.subscribe((event) => {
          send(
            `event: ask.updated\ndata: ${JSON.stringify({ id: event.id, state: event.state })}\n\n`,
          );
        });
        const unsubscribePins = pins?.subscribe((event) => {
          send(`event: pin.updated\ndata: ${JSON.stringify({ key: event.key })}\n\n`);
        });
        const unsubscribePosts = posts?.subscribe(({ threadId, unread }) => {
          send(`event: thread.updated\ndata: ${JSON.stringify({ id: threadId, unread })}\n\n`);
        });
        const unsubscribeCalls = calls?.subscribe((event) => {
          send(`event: call.updated\ndata: ${JSON.stringify(callEventJson(event))}\n\n`);
        });
        const timer = setInterval(() => send(": keepalive\n\n"), keepaliveMs);
        const onAbort = () => cleanup("abort");
        const onClosing = () => cleanup("shutdown");
        cleanup = (reason = "closed") => {
          if (closed) return;
          closed = true;
          openStreams--;
          log("sse.closed", { open_streams: openStreams, reconnect, close_reason: reason });
          unsubscribe();
          unsubscribeProgress?.();
          unsubscribeAsks?.();
          unsubscribePins?.();
          unsubscribePosts?.();
          unsubscribeCalls?.();
          clearInterval(timer);
          request.signal.removeEventListener("abort", onAbort);
          closing?.removeEventListener("abort", onClosing);
          try {
            controller.close();
          } catch {
            // already closed by a client cancel
          }
        };
        request.signal.addEventListener("abort", onAbort, { once: true });
        closing?.addEventListener("abort", onClosing, { once: true });
        if (request.signal.aborted) return cleanup("abort");
        send("event: ready\ndata: {}\n\n");
        // Nothing is replayed, so a live call says again where it stands: a change lost in a reconnect is made up.
        const live = calls?.current();
        if (live) send(`event: call.updated\ndata: ${JSON.stringify(callEventJson(live))}\n\n`);
        if (closing?.aborted) cleanup("shutdown");
      },
      cancel: () => cleanup("cancel"),
    });

    return new Response(body, {
      headers: {
        "content-type": "text/event-stream",
        "cache-control": "no-cache",
        "x-accel-buffering": "no",
      },
    });
  });
}
