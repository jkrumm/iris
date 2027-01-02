import { describe, expect, it } from "bun:test";
import { z } from "zod";
import { activityJson } from "../http/serialize.js";
import { requestOf } from "../memo/presets.js";
import { captureLogs, testPresets } from "../memo/test-support.js";
import type { MemoMode } from "../memo/memo.js";
import type { ToolLabelRule } from "../memo/step-label.js";
import type { DeliveryProgress } from "../ports/destination.js";
import { transientKind } from "../ports/transient.js";
import { SpanStatusCode } from "basalt-server/telemetry";
import type { RecordedSpan } from "basalt-server/test";
import { recorded } from "../telemetry/test-support.js";
import {
  createHermesDestination,
  IRIS_SYSTEM_MESSAGE,
  actionOf,
  parseIrisBlock,
  systemMessage,
} from "./hermes.js";

const MEMO_ID = "0f8fad5b-d9cb-469f-a165-70867728950e";
const BASE_URL = "http://127.0.0.1:1234/v1";

const env = { session_id: MEMO_ID, run_id: "r1", seq: 1, ts: 1 };

function frame(event: string, data: Record<string, unknown>): string {
  return `event: ${event}\ndata: ${JSON.stringify({ ...env, ...data })}\n\n`;
}

/** The `message` of a turn without pictures: the words, then the memo's id. */
const withMemo = (text: string, id = MEMO_ID) =>
  `${text}\n\n[Memo: ${id}, not part of the words, never copied]`;

const completed = (content: string, extra: Record<string, unknown> = {}) =>
  frame("assistant.completed", {
    message_id: "m1",
    content,
    partial: false,
    interrupted: false,
    ...extra,
  });
const runCompleted = frame("run.completed", {
  message_id: "m1",
  usage: { input_tokens: 10, output_tokens: 5, total_tokens: 15 },
});
const done = frame("done", {});
const toolStarted = (data: Record<string, unknown>) => frame("tool.started", data);
const irisBlock = (json: string) => `\n\n\`\`\`iris\n${json}\n\`\`\``;

function sseResponse(chunks: string[], status = 200): Response {
  const encoder = new TextEncoder();
  const body = new ReadableStream<Uint8Array>({
    start(controller) {
      for (const chunk of chunks) controller.enqueue(encoder.encode(chunk));
      controller.close();
    },
  });
  return new Response(body, { status, headers: { "content-type": "text/event-stream" } });
}

interface Call {
  url: string;
  init: RequestInit;
}

function fakeHermes(opts: {
  sessionStatus?: number;
  /** What `POST /api/sessions/{id}/model` answers (default 200). */
  modelStatus?: number;
  idleMs?: number;
  chat: (init: RequestInit) => Response | Promise<Response>;
  /** What `GET /api/sessions/{id}` answers, one entry per read in order (the read before the turn, then the one after); 404 once used up. */
  sessions?: Record<string, unknown>[];
  toolLabels?: ToolLabelRule[];
  now?: () => number;
  /** What `POST /v1/runs/{id}/stop` answers. */
  stop?: () => Response;
}) {
  const calls: Call[] = [];
  const reads: Call[] = [];
  const snapshots = [...(opts.sessions ?? [])];
  const fakeFetch = (async (input: string | URL | Request, init?: RequestInit) => {
    const url = String(input);
    if (init?.method === "GET") {
      reads.push({ url, init });
      const snapshot = snapshots.shift();
      // The answer's shape: the session is wrapped (read live from Hermes 2026-11-20).
      return snapshot
        ? Response.json({ object: "hermes.session", session: snapshot })
        : new Response("", { status: 404 });
    }
    calls.push({ url, init: init ?? {} });
    if (url.endsWith("/stop") && opts.stop) return opts.stop();
    if (url.endsWith("/model")) {
      return opts.modelStatus === undefined || opts.modelStatus === 200
        ? Response.json({ object: "hermes.session.model_lock", session_id: MEMO_ID })
        : Response.json({ error: { message: "lock refused" } }, { status: opts.modelStatus });
    }
    if (url.endsWith("/api/sessions")) {
      return opts.sessionStatus === 409
        ? Response.json({ error: { message: "exists", code: "session_exists" } }, { status: 409 })
        : Response.json({ id: MEMO_ID }, { status: opts.sessionStatus ?? 201 });
    }
    return opts.chat(init ?? {});
  }) as typeof fetch;
  const destination = createHermesDestination({
    baseUrl: BASE_URL,
    token: "test-token",
    fetch: fakeFetch,
    ...(opts.idleMs !== undefined ? { idleMs: opts.idleMs } : {}),
    ...(opts.toolLabels && { toolLabels: opts.toolLabels }),
    ...(opts.now && { now: opts.now }),
  });
  return { calls, reads, destination };
}

const deliver = (d: ReturnType<typeof fakeHermes>["destination"]) =>
  d.deliver({ memoId: MEMO_ID, transcript: "buy milk", mode: "auto" });

describe("hermes destination", () => {
  it("creates the session, streams the chat and returns the final reply with usage", async () => {
    const { calls, destination } = fakeHermes({
      chat: () =>
        sseResponse([
          ": keepalive\n\n",
          frame("run.started", {}),
          frame("assistant.delta", { message_id: "m1", delta: "Do" }),
          frame("assistant.completed", {
            message_id: "m0",
            content: "interim",
            partial: true,
            interrupted: false,
          }),
          completed("Done, milk is on the list."),
          runCompleted,
          done,
        ]),
    });
    const delivery = await deliver(destination);
    expect(delivery).toEqual({
      ref: MEMO_ID,
      replyText: "Done, milk is on the list.",
      thread: { id: MEMO_ID, kind: "hermes", title: "buy milk" },
      meta: { kind: null, headline: null, actions: [], steps: [] },
      usage: { inputTokens: 10, outputTokens: 5, totalTokens: 15 },
    });

    expect(calls).toHaveLength(2);
    const [create, chat] = calls;
    // The session URL drops the /v1 path of the base URL, like Hermes' /api routes require.
    expect(create?.url).toBe("http://127.0.0.1:1234/api/sessions");
    expect(JSON.parse(String(create?.init.body))).toEqual({ id: MEMO_ID, source: "iris" });
    expect(chat?.url).toBe(`http://127.0.0.1:1234/api/sessions/${MEMO_ID}/chat/stream`);
    expect(JSON.parse(String(chat?.init.body))).toEqual({
      message: withMemo("buy milk"),
      system_message: IRIS_SYSTEM_MESSAGE,
    });
    for (const call of calls) {
      expect((call.init.headers as Record<string, string>)["Authorization"]).toBe(
        "Bearer test-token",
      );
    }
  });

  it("ends the message with each memo's id and keeps the system message the same", async () => {
    const hermes = fakeHermes({ chat: () => sseResponse([completed("ok"), done]) });
    for (const memoId of ["m1", "m2"]) {
      await hermes.destination.deliver({ memoId, transcript: "x", mode: "auto", threadId: "t1" });
    }
    const bodies = hermes.calls.map((c) => JSON.parse(String(c.init.body)));
    expect(bodies.map((b) => b.message)).toEqual([withMemo("x", "m1"), withMemo("x", "m2")]);
    expect(bodies[0].system_message).toBe(bodies[1].system_message);
  });

  it("sends the pictures after the text as data URLs, and a plain string without any", async () => {
    const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
    const png = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 4, 5]);
    const withPictures = fakeHermes({ chat: () => sseResponse([completed("ok"), done]) });
    await withPictures.destination.deliver({
      memoId: MEMO_ID,
      transcript: "what is this",
      mode: "auto",
      images: [
        { type: "image/jpeg", bytes: jpeg },
        { type: "image/png", bytes: png },
      ],
    });
    expect(JSON.parse(String(withPictures.calls[1]?.init.body))).toEqual({
      message: [
        { type: "text", text: withMemo("what is this") },
        {
          type: "image_url",
          image_url: { url: `data:image/jpeg;base64,${Buffer.from(jpeg).toString("base64")}` },
        },
        {
          type: "image_url",
          image_url: { url: `data:image/png;base64,${Buffer.from(png).toString("base64")}` },
        },
      ],
      system_message: IRIS_SYSTEM_MESSAGE,
    });

    const without = fakeHermes({ chat: () => sseResponse([completed("ok"), done]) });
    await without.destination.deliver({
      memoId: MEMO_ID,
      transcript: "what is this",
      mode: "auto",
      images: [],
    });
    expect(JSON.parse(String(without.calls[1]?.init.body))).toEqual({
      message: withMemo("what is this"),
      system_message: IRIS_SYSTEM_MESSAGE,
    });
  });

  it("sends the system message for the mode the owner picked, on a new session", async () => {
    const sent: Record<MemoMode, string> = {} as Record<MemoMode, string>;
    for (const mode of ["auto", "hermes", "chat", "journal", "tab"] as const) {
      const { calls, destination } = fakeHermes({
        chat: () => sseResponse([completed("ok"), done]),
      });
      await destination.deliver({ memoId: MEMO_ID, transcript: "x", mode });
      expect(JSON.parse(String(calls[0]?.init.body))).toEqual({ id: MEMO_ID, source: "iris" });
      sent[mode] = JSON.parse(String(calls[1]?.init.body)).system_message;
    }
    expect(sent.auto).toBe(IRIS_SYSTEM_MESSAGE);
    expect(sent.hermes).toBe(IRIS_SYSTEM_MESSAGE);
    expect(sent.chat).toBe(`${IRIS_SYSTEM_MESSAGE}\nThe owner picked: Chat.`);
    expect(sent.journal).toBe(`${IRIS_SYSTEM_MESSAGE}\nThe owner picked: Journal.`);
    expect(sent.tab).toBe(`${IRIS_SYSTEM_MESSAGE}\nThe owner picked: Tab.`);
  });

  it("names the thread: the session id, kind hermes and a title from the transcript", async () => {
    const { destination } = fakeHermes({ chat: () => sseResponse([completed("ok"), done]) });
    const long = `${"word ".repeat(30)}end`;
    const first = await destination.deliver({ memoId: MEMO_ID, transcript: long, mode: "chat" });
    expect(first.thread).toEqual({
      id: MEMO_ID,
      kind: "hermes",
      title: `${"word ".repeat(11)}word…`,
    });
    const plain = await deliver(destination);
    expect(plain.thread).toEqual({ id: MEMO_ID, kind: "hermes", title: "buy milk" });
  });

  it("reassembles frames split across chunks and omits usage when run.completed has none", async () => {
    const whole = completed("split reply") + frame("run.completed", { message_id: "m1" }) + done;
    const cut = [7, 40, whole.length - 5];
    const chunks = [
      whole.slice(0, cut[0]),
      whole.slice(cut[0], cut[1]),
      whole.slice(cut[1], cut[2]),
      whole.slice(cut[2]),
    ];
    const { destination } = fakeHermes({ chat: () => sseResponse(chunks) });
    const delivery = await deliver(destination);
    expect(delivery).toMatchObject({ ref: MEMO_ID, replyText: "split reply" });
    expect("usage" in delivery).toBe(false);
  });

  it("treats 409 session_exists as success", async () => {
    const { calls, destination } = fakeHermes({
      sessionStatus: 409,
      chat: () => sseResponse([completed("ok"), done]),
    });
    expect((await deliver(destination)).replyText).toBe("ok");
    expect(calls).toHaveLength(2);
  });

  it("fails the session create on other statuses with the envelope message", async () => {
    const calls: string[] = [];
    const destination = createHermesDestination({
      baseUrl: BASE_URL,
      token: "t",
      fetch: (async (input: string | URL | Request) => {
        calls.push(String(input));
        return Response.json(
          { error: { message: "bad key", code: "unauthorized" } },
          { status: 401 },
        );
      }) as typeof fetch,
    });
    await expect(deliver(destination)).rejects.toThrow("hermes session create failed: 401 bad key");
    expect(calls).toHaveLength(1);
  });

  it("surfaces a pre-stream error envelope", async () => {
    const { destination } = fakeHermes({
      chat: () =>
        Response.json(
          { error: { message: "session_not_found", type: "x", param: null, code: "nf" } },
          { status: 404 },
        ),
    });
    await expect(deliver(destination)).rejects.toThrow("hermes chat failed: 404 session_not_found");
  });

  it("keeps a non-envelope error body out of the error and the logs, logging its length", async () => {
    const body = "secret transcript ".repeat(50);
    const { destination } = fakeHermes({ chat: () => new Response(body, { status: 400 }) });
    const { result, lines } = await captureLogs(() =>
      deliver(destination).catch((e: unknown) => e),
    );
    expect((result as Error).message).toBe("hermes chat failed: 400 no_envelope");
    expect(JSON.stringify(lines)).not.toContain("secret transcript");
    expect(lines.find((l) => l["event"] === "hermes.error_body")).toMatchObject({
      memo_id: MEMO_ID,
      status: 400,
      code: "no_envelope",
      body_chars: body.length,
    });
  });

  it.each([
    ["not JSON", "secret transcript {"],
    ["JSON without a message", JSON.stringify({ detail: "secret transcript" })],
  ])("keeps an error event that is %s out of the error and the logs", async (_name, data) => {
    const { destination } = fakeHermes({
      chat: () => sseResponse([`event: error\ndata: ${data}\n\n`, done]),
    });
    const { result, lines } = await captureLogs(() =>
      deliver(destination).catch((e: unknown) => e),
    );
    expect((result as Error).message).toBe("hermes error: unreadable_frame");
    expect(JSON.stringify(lines)).not.toContain("secret transcript");
    expect(lines.find((l) => l["event"] === "hermes.error_frame")).toMatchObject({
      memo_id: MEMO_ID,
      body_chars: data.length,
    });
  });

  it("settles a non-200 whose error body never ends, as a transient failure", async () => {
    const { destination } = fakeHermes({
      idleMs: 30,
      chat: () => new Response(new ReadableStream<Uint8Array>({ start() {} }), { status: 500 }),
    });
    const error = await deliver(destination).catch((e: unknown) => e);
    expect(error).toBeInstanceOf(Error);
    expect((error as Error).message).toBe("hermes chat failed: 500 body_unread");
    expect(transientKind(error)).toBe("after_send");
  });

  it("throws the message of an error event", async () => {
    const { destination } = fakeHermes({
      chat: () => sseResponse([frame("error", { message: "model overloaded" }), done]),
    });
    await expect(deliver(destination)).rejects.toThrow("hermes error: model overloaded");
  });

  it("throws when the stream ends without done", async () => {
    const { destination } = fakeHermes({
      chat: () => sseResponse([completed("partial answer"), runCompleted]),
    });
    await expect(deliver(destination)).rejects.toThrow("hermes stream ended without done");
  });

  it("throws when the final reply was interrupted", async () => {
    const { destination } = fakeHermes({
      chat: () => sseResponse([completed("cut off", { interrupted: true }), runCompleted, done]),
    });
    await expect(deliver(destination)).rejects.toThrow("hermes reply was interrupted");
  });

  /** A turn whose frames the test sends one by one. */
  function liveTurn(stop: () => Response, opts: { sessions?: Record<string, unknown>[] } = {}) {
    const encoder = new TextEncoder();
    let stream!: ReadableStreamDefaultController<Uint8Array>;
    const body = new ReadableStream<Uint8Array>({ start: (c) => void (stream = c) });
    const hermes = fakeHermes({ chat: () => new Response(body, { status: 200 }), stop, ...opts });
    let seen = () => {};
    const send = (...frames: string[]) => {
      for (const f of frames) stream.enqueue(encoder.encode(f));
    };
    const delivery = hermes.destination.deliver({
      memoId: MEMO_ID,
      transcript: "buy milk",
      mode: "auto",
      onProgress: () => seen(),
    });
    /** Sends two deltas and waits until both are read. */
    const stream2 = async () => {
      let left = 2;
      const read = new Promise<void>((resolve) => {
        seen = () => void (--left === 0 && resolve());
      });
      send(
        frame("assistant.delta", { delta: "\n\nBuying " }),
        frame("assistant.delta", { delta: "milk ```ir" }),
      );
      await read;
    };
    const interrupt = (usage?: Record<string, number>) => {
      send(
        completed("Operation interrupted.", { interrupted: true, partial: true }),
        frame("run.cancelled", { interrupted: true, ...(usage && { usage }) }),
        done,
      );
      stream.close();
    };
    return { ...hermes, delivery, stream2, interrupt, send, close: () => stream.close() };
  }

  it("stops the run and replies with the text streamed so far", async () => {
    const turn = liveTurn(() => Response.json({ run_id: "r1", status: "stopping" }));
    expect(await turn.destination.stop(MEMO_ID)).toBe("not_running");
    await turn.stream2();
    expect(await turn.destination.stop(MEMO_ID)).toBe("stopping");
    turn.interrupt();
    const delivery = await turn.delivery;
    expect(delivery.replyText).toBe("Buying milk");
    expect(delivery.stopped).toBe(true);
    expect(turn.calls.at(-1)?.url).toBe("http://127.0.0.1:1234/v1/runs/r1/stop");
    expect(turn.calls.at(-1)?.init.method).toBe("POST");
    expect(await turn.destination.stop(MEMO_ID)).toBe("not_running");
  });

  it("prices a stopped turn from the usage of run.cancelled", async () => {
    const turn = liveTurn(() => Response.json({ run_id: "r1", status: "stopping" }), {
      sessions: [{ id: MEMO_ID, model: "claude-haiku-5-5", api_call_count: 1 }],
    });
    await turn.stream2();
    await turn.destination.stop(MEMO_ID);
    turn.interrupt({ input_tokens: 40_000, output_tokens: 1_000, total_tokens: 41_000 });
    const delivery = await turn.delivery;
    expect(delivery.stopped).toBe(true);
    expect(delivery.costUsd).toBe(0.0045);
  });

  it("is not running when Hermes refuses the stop, and a completed reply stays a normal one", async () => {
    const turn = liveTurn(() => Response.json({}, { status: 409 }));
    await turn.stream2();
    expect(await turn.destination.stop(MEMO_ID)).toBe("not_running");
    turn.send(completed("Done."), done);
    turn.close();
    const delivery = await turn.delivery;
    expect(delivery.replyText).toBe("Done.");
    expect(delivery.stopped).toBeUndefined();
  });

  it("still throws on an interrupt after a refused stop", async () => {
    const turn = liveTurn(() => Response.json({}, { status: 404 }));
    await turn.stream2();
    await turn.destination.stop(MEMO_ID);
    turn.send(completed("cut", { interrupted: true }), done);
    turn.close();
    await expect(turn.delivery).rejects.toThrow("hermes reply was interrupted");
  });

  it("uses the last non-partial reply when several complete", async () => {
    const { destination } = fakeHermes({
      chat: () => sseResponse([completed("first"), completed("second"), done]),
    });
    expect((await deliver(destination)).replyText).toBe("second");
  });

  it("aborts a stream that goes silent for idleMs", async () => {
    const encoder = new TextEncoder();
    const { destination } = fakeHermes({
      idleMs: 30,
      chat: () =>
        new Response(
          new ReadableStream<Uint8Array>({
            start(controller) {
              controller.enqueue(encoder.encode(frame("run.started", {})));
              // never closes: Hermes went quiet mid-turn
            },
          }),
        ),
    });
    await expect(deliver(destination)).rejects.toThrow("hermes stream idle for 30 ms");
  });

  it("keeps a slow stream alive while keepalive bytes keep arriving", async () => {
    const encoder = new TextEncoder();
    const parts = [
      ": keepalive\n\n",
      ": keepalive\n\n",
      ": keepalive\n\n",
      completed("late"),
      done,
    ];
    const { destination } = fakeHermes({
      idleMs: 60,
      chat: () =>
        new Response(
          new ReadableStream<Uint8Array>({
            async pull(controller) {
              const part = parts.shift();
              if (part === undefined) return controller.close();
              await Bun.sleep(25);
              controller.enqueue(encoder.encode(part));
            },
          }),
        ),
    });
    expect((await deliver(destination)).replyText).toBe("late");
  });

  it("gives up when Hermes never answers the chat request", async () => {
    const { destination } = fakeHermes({
      idleMs: 30,
      chat: (init) =>
        new Promise<Response>((_, reject) => {
          init.signal?.addEventListener("abort", () => reject(new Error("aborted")));
        }),
    });
    await expect(deliver(destination)).rejects.toThrow("hermes did not respond within 30 ms");
  });
});

const kindOf = async (chat: (init: RequestInit) => Response | Promise<Response>) => {
  const { destination } = fakeHermes({ chat, idleMs: 30 });
  return transientKind(await deliver(destination).catch((e: unknown) => e));
};

describe("hermes destination, transient failures", () => {
  it("marks a refused connection before_send", async () => {
    const refused = Object.assign(new TypeError("fetch failed"), {
      cause: Object.assign(new Error("connect"), { code: "ECONNREFUSED" }),
    });
    expect(await kindOf(() => Promise.reject(refused))).toBe("before_send");
  });

  it("marks a 5xx after_send", async () => {
    expect(await kindOf(() => new Response("down", { status: 503 }))).toBe("after_send");
  });

  it("fails a hung call for good: no response within the idle window, or a stream gone idle", async () => {
    const silent = (init: RequestInit) =>
      new Promise<Response>((_, reject) => {
        init.signal?.addEventListener("abort", () => reject(new Error("aborted")));
      });
    expect(await kindOf(silent)).toBeNull();

    const stalled = (init: RequestInit) => {
      const body = new ReadableStream<Uint8Array>({
        start(controller) {
          controller.enqueue(new TextEncoder().encode(completed("partial")));
          init.signal?.addEventListener("abort", () => controller.error(new Error("aborted")));
        },
      });
      return new Response(body, { status: 200 });
    };
    expect(await kindOf(stalled)).toBeNull();
  });

  it("leaves a 4xx and an error event final", async () => {
    expect(await kindOf(() => new Response("nope", { status: 404 }))).toBeNull();
    expect(
      await kindOf(() => sseResponse([frame("error", { message: "overloaded" }), done])),
    ).toBeNull();
  });
});

describe("hermes destination, continuing a thread", () => {
  const THREAD = "b6d2e8a4-3f91-4c07-9a52-7e1d0c4f8b63";

  it("chats into the thread's session without creating one, sending the system message again", async () => {
    const { calls, destination } = fakeHermes({ chat: () => sseResponse([completed("ok"), done]) });
    const delivery = await destination.deliver({
      memoId: MEMO_ID,
      transcript: "and then?",
      mode: "auto",
      threadId: THREAD,
    });
    expect(calls.map((c) => c.url)).toEqual([
      `http://127.0.0.1:1234/api/sessions/${THREAD}/chat/stream`,
    ]);
    expect(JSON.parse(String(calls[0]?.init.body))).toEqual({
      message: withMemo("and then?"),
      system_message: IRIS_SYSTEM_MESSAGE,
    });
    expect(delivery).toMatchObject({ ref: THREAD, thread: { id: THREAD, kind: "hermes" } });
  });

  it("adds the picked-mode line on a continuation too", async () => {
    const { calls, destination } = fakeHermes({ chat: () => sseResponse([completed("ok"), done]) });
    await destination.deliver({
      memoId: MEMO_ID,
      transcript: "and then?",
      mode: "chat",
      threadId: THREAD,
    });
    expect(calls).toHaveLength(1);
    expect(JSON.parse(String(calls[0]?.init.body))).toEqual({
      message: withMemo("and then?"),
      system_message: systemMessage("chat"),
    });
  });
});

/** The spans emitted while `fn` runs, by name. */
async function captureSpans(fn: () => Promise<unknown>): Promise<Map<string, RecordedSpan>> {
  const { spans } = await recorded(fn);
  return new Map(spans.map((span) => [span.name, span]));
}

const attributesOf = (span: RecordedSpan | undefined): Record<string, unknown> => ({
  ...span?.attributes,
});

const HAIKU = "claude-haiku-5-5";
const runCompletedWithCache = frame("run.completed", {
  message_id: "m1",
  usage: {
    input_tokens: 40_000,
    output_tokens: 1_000,
    total_tokens: 41_000,
    cache_read_tokens: 30_000,
    cache_write_tokens: 5_000,
    api_calls: 4,
  },
});

describe("hermes destination, timing and usage", () => {
  const stream = (usageFrame = runCompleted) =>
    sseResponse([
      frame("run.started", {}),
      frame("assistant.delta", { message_id: "m1", delta: "Do" }),
      completed("Done."),
      usageFrame,
      done,
    ]);
  const turn = { id: MEMO_ID, model: HAIKU, api_call_count: 4 };

  it("puts the time to the first frame and the first token on the chat span", async () => {
    const { destination } = fakeHermes({ chat: () => stream() });
    const spans = await captureSpans(() => deliver(destination));
    const attrs = attributesOf(spans.get("hermes.chat_stream"));
    expect(attrs["first_frame_ms"]).toBeGreaterThanOrEqual(0);
    expect(attrs["first_token_ms"]).toBeGreaterThanOrEqual(attrs["first_frame_ms"] as number);
    expect(attrs["headers_ms"]).toBeGreaterThanOrEqual(0);
  });

  it("keeps the first-frame time on a turn that fails after it", async () => {
    const { destination } = fakeHermes({
      chat: () =>
        sseResponse([frame("run.started", {}), frame("error", { message: "overloaded" })]),
    });
    const spans = await captureSpans(() => deliver(destination).catch(() => undefined));
    const span = spans.get("hermes.chat_stream");
    expect(span?.status.code).toBe(SpanStatusCode.ERROR);
    expect(attributesOf(span)["first_frame_ms"]).toBeGreaterThanOrEqual(0);
    expect(attributesOf(span)).not.toHaveProperty("first_token_ms");
  });

  it("takes the cache counts and the call count from run.completed when it has them", async () => {
    const { destination, reads } = fakeHermes({
      chat: () => stream(runCompletedWithCache),
      sessions: [turn, turn],
    });
    const spans = await captureSpans(async () => {
      const delivery = await deliver(destination);
      expect(delivery.usage).toEqual({
        inputTokens: 40_000,
        outputTokens: 1_000,
        totalTokens: 41_000,
        cacheReadTokens: 30_000,
        cacheWriteTokens: 5_000,
        apiCalls: 4,
        model: HAIKU,
      });
      // 5k uncached input, 30k read, 5k written, 1k output at the Haiku rates.
      expect(delivery.costUsd).toBe(0.001925);
      expect(delivery.costEstimated).toBe(true);
    });
    expect(attributesOf(spans.get("hermes.chat_stream"))).toMatchObject({
      input_tokens: 40_000,
      output_tokens: 1_000,
      cache_read_tokens: 30_000,
      cache_write_tokens: 5_000,
      api_calls: 4,
      model: HAIKU,
      cost_usd: 0.001925,
      cost_estimated: true,
    });
    // A session this call created is not read before its turn: one read, after it.
    expect(reads).toHaveLength(1);
  });

  it("reads the counts off the new session when run.completed has none", async () => {
    const { destination } = fakeHermes({
      chat: () => stream(),
      sessions: [{ ...turn, cache_read_tokens: 6, cache_write_tokens: 2, api_call_count: 3 }],
    });
    const delivery = await deliver(destination);
    expect(delivery.usage).toEqual({
      inputTokens: 10,
      outputTokens: 5,
      totalTokens: 15,
      cacheReadTokens: 6,
      cacheWriteTokens: 2,
      apiCalls: 3,
      model: HAIKU,
    });
  });

  it("counts only this turn's share of a continued session's totals", async () => {
    const { destination, reads } = fakeHermes({
      chat: () => stream(),
      sessions: [
        { ...turn, cache_read_tokens: 100, cache_write_tokens: 40, api_call_count: 5 },
        { ...turn, cache_read_tokens: 130, cache_write_tokens: 45, api_call_count: 8 },
      ],
    });
    const delivery = await destination.deliver({
      memoId: MEMO_ID,
      transcript: "and then?",
      mode: "auto",
      threadId: "b6d2e8a4-3f91-4c07-9a52-7e1d0c4f8b63",
    });
    expect(delivery.usage).toMatchObject({ cacheReadTokens: 30, cacheWriteTokens: 5, apiCalls: 3 });
    expect(reads).toHaveLength(2);
  });

  const aux = (task: string, model: string, tokens: Record<string, number>) => ({
    task,
    model,
    billing_provider: "custom",
    api_call_count: 1,
    input_tokens: 0,
    output_tokens: 0,
    cache_read_tokens: 0,
    cache_write_tokens: 0,
    reasoning_tokens: 0,
    ...tokens,
  });
  const continued = async (before: unknown, after: unknown) => {
    const totals = { ...turn, cache_read_tokens: 0, cache_write_tokens: 0 };
    const { destination } = fakeHermes({
      chat: () => stream(),
      sessions: [
        { ...totals, api_call_count: 5, auxiliary_usage: before },
        { ...totals, api_call_count: 6, auxiliary_usage: after },
      ],
    });
    return captureLogs(() =>
      destination.deliver({
        memoId: MEMO_ID,
        transcript: "and then?",
        mode: "auto",
        threadId: "b6d2e8a4-3f91-4c07-9a52-7e1d0c4f8b63",
      }),
    );
  };
  // The main loop of `stream()` at Haiku rates: 10 input and 5 output tokens.
  const roundedUsd = (usd: number) => Math.round(usd * 1e6) / 1e6;
  const MAIN_USD = roundedUsd((10 * 0.1 + 5 * 0.5) / 1e6);

  it("adds the turn's share of the auxiliary requests, each at its own model's rate", async () => {
    const title = aux("title_generation", HAIKU, { input_tokens: 800, output_tokens: 20 });
    const { result } = await continued(
      [title],
      [
        // Grown by 1000 input and 40 output.
        { ...title, input_tokens: 1_800, output_tokens: 60 },
        // New in this turn; its input tokens are the uncached ones.
        aux("compression", "claude-sonnet-5-6", {
          input_tokens: 10_000,
          output_tokens: 2_000,
          cache_read_tokens: 20_000,
          cache_write_tokens: 4_000,
          reasoning_tokens: 500,
        }),
      ],
    );
    const titleUsd = (1_000 * 0.1 + 40 * 0.5) / 1e6;
    const compressionUsd = (10_000 * 2 + 2_000 * 10 + 20_000 * 0.1 + 4_000 * 2.5) / 1e6;
    expect(result.costUsd).toBe(roundedUsd(MAIN_USD + titleUsd + compressionUsd));
    // The token counts stay the main loop's.
    expect(result.usage).toMatchObject({ inputTokens: 10, outputTokens: 5 });
  });

  it("counts the auxiliary requests of a session this call created", async () => {
    const title = aux("title_generation", HAIKU, { input_tokens: 10_000 });
    const { destination } = fakeHermes({
      chat: () => stream(),
      sessions: [{ ...turn, auxiliary_usage: [title] }],
    });
    expect((await deliver(destination)).costUsd).toBe(roundedUsd(MAIN_USD + 0.001));
  });

  it("leaves out an auxiliary model with no rate and says so", async () => {
    const { result, lines } = await continued(
      [],
      [aux("approval", "some-other-model", { input_tokens: 500 })],
    );
    expect(result.costUsd).toBe(roundedUsd(MAIN_USD));
    expect(lines.find((l) => l["event"] === "hermes.auxiliary_unpriced")).toMatchObject({
      memo_id: MEMO_ID,
      models: "some-other-model",
    });
  });

  it.each([
    ["the read before carries none", undefined, []],
    ["the read after is unreadable", [], [{ task: "vision" }]],
  ])("prices the main loop alone and says so when %s", async (_, before, after) => {
    const { result, lines } = await continued(before, after);
    expect(result.costUsd).toBe(roundedUsd(MAIN_USD));
    expect(lines.find((l) => l["event"] === "hermes.auxiliary_usage_unknown")).toMatchObject({
      memo_id: MEMO_ID,
    });
  });

  it("reports no cache counts for a retried session whose earlier totals cannot be read", async () => {
    // 409: the session exists from an earlier run, so its totals are not this turn's; the read before the turn fails.
    const { destination } = fakeHermes({
      sessionStatus: 409,
      chat: () => stream(),
      sessions: [],
    });
    const delivery = await deliver(destination);
    expect(delivery.usage).toEqual({ inputTokens: 10, outputTokens: 5, totalTokens: 15 });
    // No model, no rate: no cost, and the log says why.
    expect(delivery).not.toHaveProperty("costUsd");
  });

  it("logs a turn it cannot price, with the model, and still delivers", async () => {
    const { destination } = fakeHermes({
      chat: () => stream(),
      sessions: [{ id: MEMO_ID, model: "some-other-model", api_call_count: 2 }],
    });
    const { result, lines } = await captureLogs(() => deliver(destination));
    expect(result.replyText).toBe("Done.");
    expect(result).not.toHaveProperty("costUsd");
    expect(lines.find((l) => l["event"] === "hermes.cost_unpriced")).toMatchObject({
      memo_id: MEMO_ID,
      model: "some-other-model",
    });
  });

  it("reports no counts, and no zeros, when the session shows no model call beyond the turn's start", async () => {
    // What a session that did not count the turn looks like: zero calls, no model.
    const stale = { id: MEMO_ID, model: null, api_call_count: 0, cache_read_tokens: 0 };
    const { destination } = fakeHermes({ chat: () => stream(), sessions: [stale] });
    const { result: delivery, lines } = await captureLogs(() => deliver(destination));
    expect(delivery.usage).toEqual({ inputTokens: 10, outputTokens: 5, totalTokens: 15 });
    // The log names the read, not the price table.
    expect(lines.find((l) => l["event"] === "hermes.session_totals_unknown")).toMatchObject({
      failed_read: "after",
    });
    expect(lines.map((l) => l["event"])).not.toContain("hermes.cost_unpriced");
  });

  it("names the read before the turn when a continuation's totals cannot be read", async () => {
    const { destination } = fakeHermes({ chat: () => stream(), sessions: [] });
    const { lines } = await captureLogs(() =>
      destination.deliver({
        memoId: MEMO_ID,
        transcript: "and then?",
        mode: "auto",
        threadId: "b6d2e8a4-3f91-4c07-9a52-7e1d0c4f8b63",
      }),
    );
    expect(lines.find((l) => l["event"] === "hermes.session_totals_unknown")).toMatchObject({
      failed_read: "before",
    });
  });

  it("delivers when the session read answers garbage", async () => {
    const { destination } = fakeHermes({
      chat: () => stream(),
      sessions: [{ model: 7, cache_read_tokens: "many" }],
    });
    const delivery = await deliver(destination);
    expect(delivery.usage).toEqual({ inputTokens: 10, outputTokens: 5, totalTokens: 15 });
  });
});

describe("systemMessage", () => {
  it("is the Iris message, plus the owner's pick for chat, journal and tab only", () => {
    expect(IRIS_SYSTEM_MESSAGE).toContain("```iris");
    expect(systemMessage("auto")).toBe(IRIS_SYSTEM_MESSAGE);
    expect(systemMessage("hermes")).toBe(IRIS_SYSTEM_MESSAGE);
    expect(systemMessage("transcribe")).toBe(IRIS_SYSTEM_MESSAGE);
    expect(systemMessage("chat")).toBe(`${IRIS_SYSTEM_MESSAGE}\nThe owner picked: Chat.`);
    expect(systemMessage("journal")).toBe(`${IRIS_SYSTEM_MESSAGE}\nThe owner picked: Journal.`);
    expect(systemMessage("tab")).toBe(`${IRIS_SYSTEM_MESSAGE}\nThe owner picked: Tab.`);
  });

  it("names mode call for a task of a live call, which the iris skill's call reference reads", () => {
    const message = systemMessage("call");

    expect(message).toContain("Mode: call");
    expect(message).toContain("live voice call");
    expect(message).toContain("```iris");
    expect(message).not.toContain("voice memo");
  });
});

const FENCE = (json: string) => "```iris\n" + json + "\n```";
const valid = JSON.stringify({ kind: "Task", headline: "Buy milk" });

describe("parseIrisBlock", () => {
  it("finds a block written on one line, and not a tag that merely starts with iris", () => {
    const json = '{"kind":"task","headline":"x","spoken":"y"}';
    const one = parseIrisBlock(`Done. \`\`\`iris ${json}\`\`\``);
    expect(one.meta?.kind).toBe("task");
    expect(one.reply).toBe("Done.");
    expect(parseIrisBlock(`Done.\n\`\`\`irisfoo\n${json}\n\`\`\``).invalid).toBe("missing_block");
  });

  it("reads a valid block and cuts the fence and the whitespace before it from the reply", () => {
    expect(parseIrisBlock(`Done.\n\n${FENCE(valid)}`)).toEqual({
      reply: "Done.",
      meta: {
        kind: "task",
        headline: "Buy milk",
      },
    });
  });

  it("takes the last of two fences and cuts only that one", () => {
    const first = JSON.stringify({ kind: "a", headline: "First", spoken: "1" });
    const result = parseIrisBlock(`x\n${FENCE(first)}\nmid\n${FENCE(valid)}`);
    expect(result.meta?.kind).toBe("task");
    expect(result.meta?.headline).toBe("Buy milk");
    expect(result.reply).toBe(`x\n${FENCE(first)}\nmid`);
  });

  it("ignores extra keys and keeps the text after the fence", () => {
    const json = JSON.stringify({ kind: "note", headline: "H", spoken: "S", extra: 1 });
    const result = parseIrisBlock(`before\n${FENCE(json)}\nafter`);
    expect(result.meta).toEqual({
      kind: "note",
      headline: "H",
    });
    expect(result.reply).toBe("before\nafter");
  });

  it("clips the headline to 60 code points and normalises the kind", () => {
    const json = JSON.stringify({
      kind: "  Task Item  ",
      headline: `  ${"ä".repeat(80)}  `,
      spoken: "S",
    });
    const { meta } = parseIrisBlock(FENCE(json));
    expect(meta?.kind).toBe("task item");
    // oxlint-disable-next-line typescript/no-misused-spread -- the limit counts code points
    expect([...(meta?.headline ?? "")]).toHaveLength(60);
    expect(meta?.headline?.endsWith("…")).toBe(true);
    const long = parseIrisBlock(FENCE(JSON.stringify({ kind: "k".repeat(40), headline: "H" })));
    // oxlint-disable-next-line typescript/no-misused-spread -- the limit counts code points
    expect([...(long.meta?.kind ?? "")]).toHaveLength(24);
  });

  it("leaves the headline null for a blank headline and the kind null for a blank kind", () => {
    expect(
      parseIrisBlock(FENCE(JSON.stringify({ kind: "note", headline: "   ", spoken: "S" }))).meta,
    ).toEqual({ kind: "note", headline: null });
    expect(
      parseIrisBlock(FENCE(JSON.stringify({ kind: " ", headline: "H", spoken: "S" }))).meta?.kind,
    ).toBeNull();
  });

  it("returns no meta and the reply as is without a fence", () => {
    expect(parseIrisBlock("just text\n")).toEqual({
      reply: "just text\n",
      meta: null,
      invalid: "missing_block",
    });
  });

  it("strips an invalid block anyway and says why", () => {
    expect(parseIrisBlock(`Hi\n${FENCE("{nope")}`)).toEqual({
      reply: "Hi",
      meta: null,
      invalid: "invalid_json",
    });
    expect(parseIrisBlock(`Hi\n${FENCE(JSON.stringify({ kind: "k" }))}`)).toEqual({
      reply: "Hi",
      meta: null,
      invalid: "invalid_shape: headline",
    });
    expect(parseIrisBlock(`Hi\n${FENCE(JSON.stringify({ headline: "h" }))}`)).toEqual({
      reply: "Hi",
      meta: null,
      invalid: "invalid_shape: kind",
    });
  });
});

describe("hermes destination, the iris block and tools", () => {
  const run = async (chunks: string[]) => {
    const { destination } = fakeHermes({ chat: () => sseResponse(chunks) });
    return deliver(destination);
  };

  it("returns the parsed meta and the reply without the block", async () => {
    const delivery = await run([completed(`Added.${irisBlock(valid)}`), runCompleted, done]);
    expect(delivery.replyText).toBe("Added.");
    expect(delivery.meta).toEqual({
      kind: "task",
      headline: "Buy milk",
      actions: [],
      steps: [],
    });
  });

  it("collects tool names from tool.started frames: deduplicated, first-seen order, names only", async () => {
    const delivery = await run([
      toolStarted({ tool_name: "web_search", args: { q: "secret query" } }),
      toolStarted({ tool_name: "write_file", preview: "secret" }),
      toolStarted({ tool_name: "web_search" }),
      completed("ok"),
      done,
    ]);
    expect(delivery.meta?.actions).toEqual(["web_search", "write_file"]);
    expect(JSON.stringify(delivery.meta)).not.toContain("secret");
  });

  it("records the loaded skill for skill_view, drops the iris skill and a skill_view without a usable name", async () => {
    const delivery = await run([
      toolStarted({ tool_name: "skill_view", args: { name: "iris" } }),
      toolStarted({ tool_name: "web_search" }),
      toolStarted({ tool_name: "skill_view", args: { name: "capture", file_path: "secret.md" } }),
      toolStarted({ tool_name: "skill_view" }),
      toolStarted({ tool_name: "skill_view", args: { name: 7 } }),
      toolStarted({ tool_name: "skill_view", args: "capture" }),
      toolStarted({ tool_name: "skill_view", args: { name: "  " } }),
      toolStarted({ tool_name: "skill_view", args: { name: "plugin:herdr" } }),
      toolStarted({ tool_name: "skill_view", args: { name: "capture" } }),
      toolStarted({ tool_name: "skill_view", args: { name: "productivity/obsidian" } }),
      toolStarted({ tool_name: "web_search" }),
      completed("ok"),
      done,
    ]);
    expect(delivery.meta?.actions).toEqual(["web_search", "capture", "herdr", "obsidian"]);
    expect(JSON.stringify(delivery.meta)).not.toContain("secret");
  });

  it("actionOf cuts a plugin prefix and a path to the last segment, and drops iris however it is spelled", () => {
    expect(actionOf({ tool_name: "terminal", args: { name: "iris" } })).toBe("terminal");
    expect(actionOf({ tool_name: "skill_view", args: { name: "plugin:03-x/axolotl" } })).toBe(
      "axolotl",
    );
    expect(actionOf({ tool_name: "skill_view", args: { name: "my-plugin:iris" } })).toBeNull();
    expect(actionOf({ tool_name: "skill_view", args: { name: "tools/iris" } })).toBeNull();
    expect(actionOf({ tool_name: "skill_view", args: null })).toBeNull();
  });

  it("keeps at most 12 actions", async () => {
    const frames = Array.from({ length: 20 }, (_, i) => toolStarted({ tool_name: `tool_${i}` }));
    const delivery = await run([...frames, completed("ok"), done]);
    expect(delivery.meta?.actions).toEqual(Array.from({ length: 12 }, (_, i) => `tool_${i}`));
  });

  it("ignores a tool frame without a tool name", async () => {
    const delivery = await run([
      toolStarted({ tool_name: 7 }),
      toolStarted({ name: "x" }),
      toolStarted({ tool_name: "ok_tool" }),
      completed("ok"),
      done,
    ]);
    expect(delivery.meta?.actions).toEqual(["ok_tool"]);
  });

  it("logs hermes.meta_invalid with a reason and never the reply", async () => {
    const secret = "very secret reply";
    const cases: [string, string][] = [
      [secret, "missing_block"],
      [`${secret}${irisBlock("{broken")}`, "invalid_json"],
      [`${secret}${irisBlock(JSON.stringify({ kind: "k" }))}`, "invalid_shape: headline"],
    ];
    for (const [content, reason] of cases) {
      const { result, lines } = await captureLogs(() => run([completed(content), done]));
      expect(result.meta).toEqual({ kind: null, headline: null, actions: [], steps: [] });
      const invalid = lines.filter((l) => l["event"] === "hermes.meta_invalid");
      expect(invalid).toHaveLength(1);
      expect(invalid[0]).toMatchObject({ memo_id: MEMO_ID, reason });
      expect(JSON.stringify(lines)).not.toContain(secret);
    }
  });

  it("does not log meta_invalid for a valid block", async () => {
    const { lines } = await captureLogs(() => run([completed(`ok${irisBlock(valid)}`), done]));
    expect(lines.some((l) => l["event"] === "hermes.meta_invalid")).toBe(false);
  });
});

describe("hermes destination, progress", () => {
  const delta = (text: unknown) => frame("assistant.delta", { message_id: "m1", delta: text });
  const run = async (chunks: string[], onProgress: (p: DeliveryProgress) => void) => {
    const { destination } = fakeHermes({ chat: () => sseResponse(chunks) });
    return destination.deliver({
      memoId: MEMO_ID,
      transcript: "buy milk",
      mode: "auto",
      onProgress,
    });
  };

  it("forwards deltas in order, raw, and ignores a malformed one", async () => {
    const seen: DeliveryProgress[] = [];
    await run(
      [
        delta("\n\nDo"),
        delta(7),
        frame("assistant.delta", {}),
        delta("ne"),
        completed("Done"),
        done,
      ],
      (p) => seen.push(p),
    );
    expect(seen).toEqual([
      { type: "text", delta: "\n\nDo" },
      { type: "text", delta: "ne" },
    ]);
  });

  it("reports a tool by its action name; the iris skill yields no progress", async () => {
    const seen: DeliveryProgress[] = [];
    await run(
      [
        toolStarted({ tool_name: "skill_view", args: { name: "iris" } }),
        toolStarted({ tool_name: "skill_view", args: { name: "plugin:capture" } }),
        toolStarted({ tool_name: "terminal" }),
        completed("ok"),
        done,
      ],
      (p) => seen.push(p),
    );
    expect(seen).toEqual([
      {
        type: "step",
        step: {
          step: 1,
          tool: "capture",
          state: "started",
          title: "Read skill",
          detail: "capture",
        },
        reads: true,
      },
      { type: "step", step: { step: 2, tool: "terminal", state: "started", title: "Terminal" } },
    ]);
  });

  it("a throwing onProgress does not fail the delivery and is logged once", async () => {
    const { result, lines } = await captureLogs(() =>
      run(
        [delta("a"), delta("b"), toolStarted({ tool_name: "terminal" }), completed("ab"), done],
        () => {
          throw new Error("boom");
        },
      ),
    );
    expect(result.replyText).toBe("ab");
    expect(lines.filter((l) => l["event"] === "hermes.progress_error")).toHaveLength(1);
  });
});

describe("hermes destination: the model list", () => {
  const destinationAnswering = (body: unknown, status = 200) => {
    const urls: string[] = [];
    const destination = createHermesDestination({
      baseUrl: BASE_URL,
      token: "test-token",
      fetch: (async (input: string | URL | Request) => {
        urls.push(String(input));
        return Response.json(body, { status });
      }) as typeof fetch,
    });
    return { urls, destination };
  };

  it("is the models of the provider Hermes runs on", async () => {
    const { urls, destination } = destinationAnswering({
      provider: "gateway",
      model: "large-model",
      providers: [
        { slug: "other", models: ["foreign-model"] },
        { slug: "gateway", models: ["small-model", "large-model"] },
      ],
    });
    expect(await destination.models?.()).toEqual({
      provider: "gateway",
      models: ["small-model", "large-model"],
    });
    expect(urls).toEqual([
      `${new URL("/api/model/options", BASE_URL).href}?include_unconfigured=false`,
    ]);
  });

  it.each([
    ["a refusal", { error: "no" }, 401],
    ["no row for its provider", { provider: "gateway", providers: [] }, 200],
    ["a shape it does not know", { models: ["small-model"] }, 200],
  ])("fails on %s instead of answering an empty list", async (_name, body, status) => {
    const { destination } = destinationAnswering(body, status);
    await expect(destination.models?.()).rejects.toThrow();
  });
});

describe("hermes destination: model presets", () => {
  const ok = () => sseResponse([completed("ok"), done]);
  const bodyOf = (call: { init: RequestInit } | undefined) => JSON.parse(String(call?.init.body));
  const presets = testPresets();
  const requestOf_ = (id: string) => requestOf(presets.resolve(id).preset);

  it("sends today's exact body when no model is asked for", async () => {
    const fresh = fakeHermes({ chat: ok });
    await fresh.destination.deliver({ memoId: MEMO_ID, transcript: "x", mode: "auto" });
    expect(bodyOf(fresh.calls[1])).toEqual({
      message: withMemo("x"),
      system_message: IRIS_SYSTEM_MESSAGE,
    });

    const follow = fakeHermes({ chat: ok });
    await follow.destination.deliver({
      memoId: "m2",
      transcript: "x",
      mode: "auto",
      threadId: MEMO_ID,
    });
    expect(follow.calls).toHaveLength(1);
    expect(bodyOf(follow.calls[0])).toEqual({
      message: withMemo("x", "m2"),
      system_message: IRIS_SYSTEM_MESSAGE,
    });
  });

  it.each([
    [
      "standard",
      { provider: "gateway", model: "small-model", model_options: { reasoning_effort: "high" } },
    ],
    [
      "smart",
      { provider: "gateway", model: "large-model", model_options: { reasoning_effort: "medium" } },
    ],
    [
      "thorough",
      { provider: "gateway", model: "large-model", model_options: { reasoning_effort: "high" } },
    ],
  ])(
    "names provider, model and effort on the first turn of a conversation: %s",
    async (id, fields) => {
      const { calls, destination } = fakeHermes({ chat: ok });
      await destination.deliver({
        memoId: MEMO_ID,
        transcript: "x",
        mode: "auto",
        model: requestOf_(id),
      });
      expect(bodyOf(calls[1])).toEqual({
        message: withMemo("x"),
        system_message: IRIS_SYSTEM_MESSAGE,
        ...fields,
      });
    },
  );

  it("sends only the effort on a follow-up turn, since Hermes keeps the model but not the effort", async () => {
    const { calls, destination } = fakeHermes({ chat: ok });
    await destination.deliver({
      memoId: "m2",
      transcript: "x",
      mode: "auto",
      threadId: MEMO_ID,
      model: requestOf_("thorough"),
    });
    expect(calls).toHaveLength(1);
    expect(bodyOf(calls[0])).toEqual({
      message: withMemo("x", "m2"),
      system_message: IRIS_SYSTEM_MESSAGE,
      model_options: { reasoning_effort: "high" },
    });
  });

  it("sends no model_options for a preset without an effort", async () => {
    const { calls, destination } = fakeHermes({ chat: ok });
    await destination.deliver({
      memoId: MEMO_ID,
      transcript: "x",
      mode: "auto",
      model: { model: "m" },
    });
    expect(bodyOf(calls[1])).toEqual({
      message: withMemo("x"),
      system_message: IRIS_SYSTEM_MESSAGE,
      model: "m",
    });
  });

  it("locks the new model on the session before the turn when the conversation switches preset", async () => {
    const { calls, destination } = fakeHermes({ chat: ok });
    const { lines } = await captureLogs(() =>
      destination.deliver({
        memoId: "m2",
        transcript: "x",
        mode: "auto",
        threadId: MEMO_ID,
        model: requestOf_("smart"),
        switchModel: true,
      }),
    );
    expect(calls.map((c) => c.url)).toEqual([
      `http://127.0.0.1:1234/api/sessions/${MEMO_ID}/model`,
      `http://127.0.0.1:1234/api/sessions/${MEMO_ID}/chat/stream`,
    ]);
    expect(bodyOf(calls[0])).toEqual({
      model: "large-model",
      provider: "gateway",
      model_options: { reasoning_effort: "medium" },
    });
    // The turn after the lock names no model: the lock holds it.
    expect(bodyOf(calls[1])).toEqual({
      message: withMemo("x", "m2"),
      system_message: IRIS_SYSTEM_MESSAGE,
      model_options: { reasoning_effort: "medium" },
    });
    expect(lines.find((l) => l["event"] === "hermes.model_switched")).toMatchObject({
      model: "large-model",
    });
  });

  it("does not switch a conversation it is opening", async () => {
    const { calls, destination } = fakeHermes({ chat: ok });
    await destination.deliver({
      memoId: MEMO_ID,
      transcript: "x",
      mode: "auto",
      model: requestOf_("smart"),
      switchModel: true,
    });
    expect(calls.map((c) => c.url.split("/").at(-1))).toEqual(["sessions", "stream"]);
  });

  it("fails the turn, without sending it, when Hermes refuses the model lock", async () => {
    const { calls, destination } = fakeHermes({ chat: ok, modelStatus: 500 });
    const failure = await destination
      .deliver({
        memoId: "m2",
        transcript: "x",
        mode: "auto",
        threadId: MEMO_ID,
        model: requestOf_("smart"),
        switchModel: true,
      })
      .catch((err: unknown) => err);
    expect(String(failure)).toContain("hermes model switch failed: 500 lock refused");
    expect(calls.map((c) => c.url.split("/").at(-1))).toEqual(["model"]);
  });
});

describe("hermes destination, steps", () => {
  const ended = (event: "tool.completed" | "tool.failed", tool: string) =>
    frame(event, { message_id: "m1", tool_name: tool, preview: null, args: null });
  const started = (tool: string, args: unknown, preview: string | null = null) =>
    toolStarted({ message_id: "m1", tool_name: tool, preview, args });
  const commentary = (text: unknown, already = false) =>
    frame("assistant.commentary", { message_id: "m1", text, already_streamed: already });

  /** A clock that moves 100 ms per reading, so a step's duration is the number of readings between its two frames. */
  const ticking = () => {
    let t = 0;
    return () => (t += 100);
  };

  const run = async (
    chunks: string[],
    extra: { toolLabels?: ToolLabelRule[]; onProgress?: (p: DeliveryProgress) => void } = {},
  ) => {
    const { destination } = fakeHermes({
      chat: () => sseResponse(chunks),
      now: ticking(),
      ...(extra.toolLabels && { toolLabels: extra.toolLabels }),
    });
    return destination.deliver({
      memoId: MEMO_ID,
      transcript: "buy milk",
      mode: "auto",
      ...(extra.onProgress && { onProgress: extra.onProgress }),
    });
  };

  it("turns a recorded turn into steps with title, detail, state and duration, live and stored", async () => {
    const seen: DeliveryProgress[] = [];
    const delivery = await run(
      [
        frame("run.started", {}),
        started("skill_view", { name: "iris" }),
        ended("tool.completed", "skill_view"),
        started(
          "terminal",
          {
            command:
              "cd ~/work && FACTORY_CALLER=agent builder read flow --format json | head -c 900",
            timeout: 60,
          },
          "builder read flow --format json",
        ),
        ended("tool.completed", "terminal"),
        started("web_search", { query: "swift 6.4 release date" }),
        ended("tool.completed", "web_search"),
        completed("Done."),
        runCompleted,
        done,
      ],
      { onProgress: (p) => seen.push(p) },
    );
    expect(delivery.meta?.steps).toEqual([
      { step: 1, tool: "terminal", state: "done", title: "builder read flow", ms: 100 },
      {
        step: 2,
        tool: "web_search",
        state: "done",
        title: "Web search",
        detail: "swift 6.4 release date",
        ms: 100,
      },
    ]);
    expect(delivery.meta?.actions).toEqual(["terminal", "web_search"]);
    // Live: each step is reported when it starts and again when it ends, with the same number.
    expect(seen.map((p) => (p.type === "step" ? [p.step.step, p.step.state] : p.type))).toEqual([
      [1, "started"],
      [1, "done"],
      [2, "started"],
      [2, "done"],
    ]);
  });

  it("marks a failed tool and keeps the tool name shipped clients read", async () => {
    const delivery = await run([
      started("terminal", { command: "builder issue show 7039" }),
      ended("tool.failed", "terminal"),
      completed("It failed."),
      done,
    ]);
    expect(delivery.meta?.steps).toEqual([
      { step: 1, tool: "terminal", state: "failed", title: "builder issue show", ms: 100 },
    ]);
  });

  it("matches parallel tools to their own steps: by name, and oldest first within one name", async () => {
    const seen: DeliveryProgress[] = [];
    const delivery = await run(
      [
        started("terminal", { command: "reports mail list" }),
        started("terminal", { command: "builder read flow" }),
        started("web_search", { query: "weather" }),
        ended("tool.completed", "web_search"),
        ended("tool.failed", "terminal"),
        ended("tool.completed", "terminal"),
        completed("ok"),
        done,
      ],
      { onProgress: (p) => seen.push(p) },
    );
    expect(delivery.meta?.steps?.map((s) => [s.step, s.title, s.state])).toEqual([
      [1, "reports mail list", "failed"],
      [2, "builder read flow", "done"],
      [3, "Web search", "done"],
    ]);
    // The first end belongs to the web search, step 3, though it started last.
    const ends = seen.flatMap((p) =>
      p.type === "step" && p.step.state !== "started" ? [p.step.step] : [],
    );
    expect(ends).toEqual([3, 1, 2]);
  });

  it("does not let the iris skill's completion close another skill", async () => {
    const delivery = await run([
      started("skill_view", { name: "iris" }),
      started("skill_view", { name: "capture" }),
      ended("tool.completed", "skill_view"),
      ended("tool.failed", "skill_view"),
      completed("ok"),
      done,
    ]);
    expect(delivery.meta?.steps).toEqual([
      {
        step: 1,
        tool: "capture",
        state: "failed",
        title: "Read skill",
        detail: "capture",
        ms: 100,
      },
    ]);
  });

  it("passes the agent's own lines between tools on as steps of their own", async () => {
    const seen: DeliveryProgress[] = [];
    const delivery = await run(
      [
        started("terminal", { command: "builder read flow" }),
        ended("tool.completed", "terminal"),
        commentary("  Checking the second\n  entry now.  "),
        commentary("   "),
        commentary(7),
        completed("ok"),
        done,
      ],
      { onProgress: (p) => seen.push(p) },
    );
    expect(delivery.meta?.steps?.at(-1)).toEqual({
      step: 2,
      tool: "commentary",
      state: "done",
      title: "Checking the second entry now.",
    });
    expect(delivery.meta?.steps).toHaveLength(2);
    // A line is no tool: it is not an action.
    expect(delivery.meta?.actions).toEqual(["terminal"]);
  });

  it("applies the configured plain words and moves the command into the detail", async () => {
    const delivery = await run(
      [
        started("terminal", { command: "cd ~ && reports mail list --unread" }),
        ended("tool.completed", "terminal"),
        started("terminal", { command: "reports calendar today" }),
        ended("tool.completed", "terminal"),
        completed("ok"),
        done,
      ],
      { toolLabels: [{ tool: "terminal", match: "reports mail", title: "Liest deine Mails" }] },
    );
    expect(delivery.meta?.steps?.map((s) => [s.title, s.detail])).toEqual([
      ["Liest deine Mails", "reports mail list"],
      ["reports calendar today", undefined],
    ]);
  });

  it("keeps a secret out of every step, and logs no title, detail or command", async () => {
    const secret = "sk-proj-abcdefghijklmnop";
    const { result, lines } = await captureLogs(() =>
      run([
        started("terminal", { command: "login " + secret + " --password hunter2hunter2" }),
        ended("tool.completed", "terminal"),
        started("web_search", { query: "my password: hunter2hunter2 for the portal" }),
        ended("tool.completed", "web_search"),
        commentary("The key is " + secret + " apparently."),
        completed("ok"),
        done,
      ]),
    );
    const stored = JSON.stringify(result.meta?.steps);
    expect(stored).not.toContain("sk-proj");
    expect(stored).not.toContain("hunter2");
    expect(stored).toContain("[redacted]");
    const logged = JSON.stringify(lines);
    for (const word of ["sk-proj", "hunter2", "portal", "login", "apparently"]) {
      expect(logged).not.toContain(word);
    }
  });

  it("stores at most 60 steps but reports every one live", async () => {
    const seen: DeliveryProgress[] = [];
    const frames = Array.from({ length: 70 }, (_, i) => [
      started("terminal", { command: "builder read flow" }),
      ended(i % 2 === 0 ? "tool.completed" : "tool.failed", "terminal"),
    ]).flat();
    const delivery = await run([...frames, completed("ok"), done], {
      onProgress: (p) => seen.push(p),
    });
    expect(delivery.meta?.steps).toHaveLength(60);
    expect(delivery.meta?.steps?.[59]).toMatchObject({ step: 60, state: "failed" });
    expect(seen.filter((p) => p.type === "step")).toHaveLength(140);
    // The tool names keep their own cap (a name once).
    expect(delivery.meta?.actions).toEqual(["terminal"]);
  });

  it("closes a step whose end never came as done, without a duration", async () => {
    const delivery = await run([
      started("terminal", { command: "builder read flow" }),
      completed("ok"),
      done,
    ]);
    expect(delivery.meta?.steps).toEqual([
      { step: 1, tool: "terminal", state: "done", title: "builder read flow" },
    ]);
  });

  it("ignores an end or a line it cannot read", async () => {
    const delivery = await run([
      ended("tool.completed", "terminal"),
      frame("tool.failed", { message_id: "m1" }),
      frame("assistant.commentary", { message_id: "m1" }),
      completed("ok"),
      done,
    ]);
    expect(delivery.meta?.steps).toEqual([]);
  });

  it("reads Hermes's preview when a call has no arguments", async () => {
    const delivery = await run([
      started("terminal", null, "reports mail list --unread"),
      started("web_extract", null, "https://user:pw@docs.example.com/guide?token=abc#x"),
      completed("ok"),
      done,
    ]);
    expect(delivery.meta?.steps?.map((s) => [s.title, s.detail])).toEqual([
      ["reports mail list", undefined],
      ["Read page", "docs.example.com"],
    ]);
  });
});

describe("memo.activity for a client that predates steps", () => {
  it("still decodes as id, attempt and tool: the new fields are additions only", () => {
    // What the shipped apps' decoder reads: unknown keys are ignored.
    const Shipped = z.object({ id: z.string(), attempt: z.number(), tool: z.string() });
    const wire = activityJson({
      type: "activity",
      id: "m1",
      attempt: 2,
      step: 3,
      tool: "terminal",
      state: "done",
      title: "builder read flow",
      detail: "x",
      ms: 5,
    });
    expect(Shipped.parse(JSON.parse(JSON.stringify(wire)))).toEqual({
      id: "m1",
      attempt: 2,
      tool: "terminal",
    });
  });
});
