import type { CallCost } from "./cost.js";
import { describe, expect, it } from "bun:test";
import { until } from "basalt-server/test";
import { createHermesDestination, systemMessage, WARM_UP_MESSAGE } from "../adapters/hermes.js";
import { createReplyAssets } from "../memo/reply-assets.js";
import { createReplyProgress } from "../memo/progress.js";
import { fakeAudio } from "../memo/test-support.js";
import { call, PHONE, testApp } from "../http/test-support.js";
import { createStepHandlers } from "../pipeline/steps.js";
import type { Delivery, Destination } from "../ports/destination.js";
import {
  fakeAgenda,
  fakeAssetStore,
  fakeDestination,
  fakeDiagramRenderer,
  fakeLiveDoor,
  fakeNotifier,
  fakeSummarizer,
  fakeTimer,
  type FakeLiveDoor,
} from "../ports/fakes.js";
import type { Agenda } from "../ports/agenda.js";
import type { Summarizer } from "../ports/summarizer.js";
import { TransientError } from "../ports/transient.js";
import { LiveDoorError, type LiveEvent } from "../ports/live.js";
import type { CallTiming } from "./timing.js";
import type { Timer } from "../ports/clock.js";

interface Gate {
  params: Parameters<Destination["deliver"]>[0];
  release(reply: string): void;
  fail(error: Error): void;
}

/** A Hermes whose turns end when the test says so, each reporting one tool step first. */
function gatedHermes(steps: string[] = ["Looking at the calendar"], reads = false) {
  const inner = fakeDestination({ sessionPerMemo: true });
  const gates: Gate[] = [];
  const stopped: string[] = [];
  /** How many stops fail before one is taken. */
  const flaky = { stops: 0 };
  const destination: Destination = {
    // Like Hermes: a stopped turn resolves with what it had, marked.
    stop: async (memoId) => {
      const gate = gates.find((g) => g.params.memoId === memoId);
      if (!gate) return "not_running";
      if (flaky.stops-- > 0) throw new Error("hermes stop failed: 503");
      stopped.push(memoId);
      gate.release("");
      return "stopping";
    },
    async deliver(params) {
      steps.forEach((title, i) => {
        params.onProgress?.({
          type: "step",
          step: { step: i + 1, tool: "calendar", state: "started", title },
          ...(reads && { reads: true }),
        });
      });
      const reply = await new Promise<string>((release, fail) => {
        gates.push({
          params,
          release,
          fail: (error) => fail(error),
        });
      });
      const delivery: Delivery = await inner.deliver(params);
      return {
        ...delivery,
        replyText: reply,
        ...(stopped.includes(params.memoId) && { stopped: true }),
      };
    },
  };
  return { destination, gates, stopped, flaky, calls: () => gates.map((gate) => gate.params) };
}

function setup(
  options: {
    live?: FakeLiveDoor | false;
    steps?: string[];
    /** The steps only look something up. */
    reads?: boolean;
    flushMs?: number;
    settleMs?: number;
    timer?: Timer;
    holdMs?: number;
    progressGapMs?: number;
    agenda?: Agenda;
    warmUp?: Destination["warmUp"];
    /** Names an ended call; default none. */
    titler?: Pick<Summarizer, "title">;
  } = {},
) {
  const hermes = gatedHermes(options.steps, options.reads);
  const pushes = fakeNotifier();
  const assets = fakeAssetStore();
  const progress = createReplyProgress({ intervalMs: 0 });
  const live = options.live ?? fakeLiveDoor({ echo: false });
  const ctx = testApp({
    assets,
    progress,
    live,
    stopTurn: hermes.destination.stop,
    ...(options.warmUp && { warmUp: options.warmUp }),
    ...(options.titler && { callSummarizer: options.titler }),
    ...(options.agenda && { callAgenda: options.agenda }),
    ...(options.flushMs !== undefined && { callFlushMs: options.flushMs }),
    ...(options.settleMs !== undefined && { callSettleMs: options.settleMs }),
    ...(options.timer && { callTimer: options.timer }),
    ...(options.holdMs !== undefined && { callHoldMs: options.holdMs }),
    ...(options.progressGapMs !== undefined && { callProgressGapMs: options.progressGapMs }),
    handlers: (store, { replyAsks, callTurns }) =>
      createStepHandlers({
        store,
        audio: fakeAudio(),
        destination: hermes.destination,
        summarizer: fakeSummarizer(),
        notifier: pushes,
        progress,
        calls: callTurns,
        replyAssets: createReplyAssets({
          store,
          assets,
          renderer: fakeDiagramRenderer(),
          onCommitted: replyAsks.sync,
        }),
      }),
  });
  return { ...ctx, hermes, pushes, fake: live === false ? undefined : live };
}

type Setup = ReturnType<typeof setup>;

const WEBSOCKET = { transport: { type: "websocket" } };

interface Started {
  id: string;
  conversationId: string;
  state: string;
  language: string;
  answer?: string;
  limits: { maxSeconds: number; idleSeconds: number };
}

const start = (ctx: Setup, json: Record<string, unknown> = WEBSOCKET, headers = PHONE) =>
  call(ctx.app, { method: "POST", path: "/v1/calls", headers, json });

async function started(ctx: Setup, json: Record<string, unknown> = WEBSOCKET) {
  const res = await start(ctx, json);
  expect(res.status).toBe(201);
  return (await res.json()) as Started;
}

const end = (ctx: Setup, id: string) =>
  call(ctx.app, { method: "POST", path: `/v1/calls/${id}/end` });

interface CallBody {
  id: string;
  state: string;
  seconds: number | null;
  reason: string | null;
  endedAt: string | null;
}
interface DetailBody {
  call: CallBody;
  messages: { role: string; content: string }[];
  cost: CallCost;
  timing?: CallTiming;
}
const detail = async (ctx: Setup, id: string) =>
  (await (await call(ctx.app, { path: `/v1/calls/${id}` })).json()) as DetailBody;

const hear = (ctx: Setup, delta: string) =>
  ctx.fake?.emit({ type: "session.input_transcript.delta", delta, start_ms: 0, end_ms: 1 });
const speak = (ctx: Setup, delta: string) =>
  ctx.fake?.emit({ type: "session.output_transcript.delta", delta, start_ms: 0, end_ms: 1 });
const delegate = (ctx: Setup, id: string) =>
  ctx.fake?.emit({
    type: "session.delegation.created",
    delegation: { id, type: "delegation", target: "client" },
    offset_ms: 1000,
  });

const commentaries = (ctx: Setup, delegationId?: string): LiveEvent[] =>
  (ctx.fake?.sent ?? []).filter(
    (event) =>
      event.type === "session.commentary.append" &&
      (delegationId === undefined || event["delegation_id"] === delegationId),
  );
const contents = (events: LiveEvent[]) => events.map((event) => String(event["content"]));
/** The silent context with words in it (the empty one only stops the provider's own "let me look"). */
const thoughts = (ctx: Setup, delegationId?: string): LiveEvent[] =>
  (ctx.fake?.sent ?? []).filter(
    (event) =>
      event.type === "session.thinking.append" &&
      event["content"] !== "" &&
      (delegationId === undefined || event["delegation_id"] === delegationId),
  );

interface ThreadBody {
  thread: { title: string };
  memos: {
    id: string;
    kind?: string;
    state: string;
    summary: { headline: string } | null;
    replyArtifacts?: { kind: string }[];
  }[];
  messages: { role: string; content: string; memoId: string }[];
}
const thread = async (ctx: Setup, id: string) =>
  (await (await call(ctx.app, { path: `/v1/threads/${id}` })).json()) as ThreadBody;

/** The real Hermes adapter over a fake gateway that records its requests; the warm-up's chat turn answers `status` and reports its usage. */
function warmingHermes(status = 200) {
  const requests: { method: string; path: string; body: Record<string, unknown> }[] = [];
  const doFetch = (async (input: string | URL | Request, init?: RequestInit) => {
    const { pathname } = new URL(String(input));
    const method = init?.method ?? "GET";
    const body = typeof init?.body === "string" ? JSON.parse(init.body) : {};
    requests.push({ method, path: pathname, body });
    if (method === "DELETE") return new Response("{}");
    if (pathname === "/api/sessions") return new Response("{}", { status: 201 });
    if (method === "GET") {
      const session = { model: "claude-haiku-5-5", api_call_count: 1 };
      return Response.json({ object: "hermes.session", session });
    }
    const usage = { input_tokens: 40_000, output_tokens: 1_000, total_tokens: 41_000 };
    return new Response(
      `event: run.completed\ndata: ${JSON.stringify({ usage })}\n\nevent: done\ndata: {}\n\n`,
      { status },
    );
  }) as typeof fetch;
  const hermes = createHermesDestination({
    baseUrl: "http://hermes.test",
    token: "t",
    fetch: doFetch,
  });
  return { warmUp: hermes.warmUp, requests };
}

describe("the warm-up turn of a call start", () => {
  it("runs one throwaway call turn in a session of its own and deletes it", async () => {
    const { warmUp, requests } = warmingHermes();
    const ctx = setup({ warmUp });
    const body = await started(ctx);
    await ctx.calls.idle();

    const id = String(requests[0]?.body["id"]);
    expect(id).not.toBe(body.id);
    expect(requests).toEqual([
      { method: "POST", path: "/api/sessions", body: { id, source: "iris" } },
      {
        method: "POST",
        path: `/api/sessions/${id}/chat/stream`,
        body: { message: WARM_UP_MESSAGE, system_message: systemMessage("call") },
      },
      { method: "GET", path: `/api/sessions/${id}`, body: {} },
      { method: "DELETE", path: `/api/sessions/${id}`, body: {} },
    ]);
    // No memo, no message and no push: the call's own entry is all there is.
    const entry = await thread(ctx, body.conversationId);
    expect(entry.memos.map((memo) => memo.id)).toEqual([body.id]);
    expect(entry.messages).toEqual([]);
    expect(ctx.pushes.calls).toEqual([]);
    await end(ctx, body.id);
    // 40k input and 1k output at the Haiku rates, in the call's cost.
    const { cost } = await detail(ctx, body.id);
    expect(cost.hermesUsd).toBe(0.0045);
    // The fake door reported no voice cost.
    expect(cost).toMatchObject({ complete: true, turns: 0, voiceUsd: null, unknownParts: 1 });
  });

  it("changes nothing about the call when Hermes refuses the turn, and still deletes the session", async () => {
    const { warmUp, requests } = warmingHermes(503);
    const ctx = setup({ warmUp });
    const body = await started(ctx);
    await ctx.calls.idle();

    expect(body.state).toBe("live");
    expect((await detail(ctx, body.id)).call.state).toBe("live");
    expect(requests.map((request) => request.method)).toEqual(["POST", "POST", "DELETE"]);
    await end(ctx, body.id);
  });

  it("never holds the call start, and a drain gives it up", async () => {
    let given: AbortSignal | undefined;
    const ctx = setup({
      warmUp: (signal) => {
        given = signal;
        return new Promise((_, reject) => {
          signal.addEventListener("abort", () => reject(new Error("given up")), { once: true });
        });
      },
    });
    await started(ctx);
    await ctx.calls.stop();
    await ctx.calls.idle();
    expect(given?.aborted).toBe(true);
  });
});

describe("POST /v1/calls", () => {
  it("creates a session with the voice model's instructions and attaches the sideband", async () => {
    const ctx = setup();
    const body = await started(ctx);

    expect(body).toMatchObject({ state: "live", language: "de", conversationId: body.id });
    expect(body.answer).toBeUndefined();
    expect(body.limits).toEqual({ maxSeconds: 1800, idleSeconds: 180 });
    expect(ctx.fake?.created).toHaveLength(1);
    expect(ctx.fake?.created[0]?.transport).toEqual({ type: "websocket" });
    expect(ctx.fake?.created[0]?.instructions).toContain("Hermes");
    expect(ctx.fake?.created[0]?.instructions).toContain("Delegation policy:");
    expect(ctx.fake?.attached()).toBe(true);
    // The call is one entry of a new conversation.
    const entry = await thread(ctx, body.conversationId);
    expect(entry.memos).toEqual([
      expect.objectContaining({ id: body.id, kind: "call", state: "notified" }),
    ]);
    expect(entry.memos[0]?.summary?.headline).toBe("Anruf läuft");
  });

  it("starts with today's and tomorrow's appointments, and without them when they cannot be read", async () => {
    // The test clock's day.
    const today = "2026-01-01";
    const agenda = fakeAgenda({
      appointments: [
        { title: "Zahnarzt", start: today, end: today, allDay: true, calendar: "personal" },
      ],
    });
    const ctx = setup({ agenda });
    await started(ctx);
    expect(ctx.fake?.created[0]?.instructions).toContain("ganztägig Zahnarzt (privat)");
    expect(agenda.calls[0]?.days).toBe(4);

    const unread = setup({ agenda: fakeAgenda({ failWith: new Error("work calendar down") }) });
    await started(unread);
    expect(unread.fake?.created[0]?.instructions).not.toContain("Seine Termine");
  });

  it("hands the phone's offer to the door and returns its answer; English by the device's language", async () => {
    const ctx = setup();
    const body = await started(ctx, { offer: "v=0 offer", language: "en-GB" });

    expect(body.answer).toBe("v=0 fake-answer");
    expect(body.language).toBe("en");
    expect(ctx.fake?.created[0]?.transport).toEqual({ type: "webrtc", sdp: "v=0 offer" });
    expect(ctx.fake?.created[0]?.instructions).toContain("You are the voice of Hermes");
  });

  it("starts with the pins and the last messages of the conversation it continues", async () => {
    const ctx = setup();
    ctx.pins.put({
      key: "today",
      input: {
        title: "Heute",
        from: "script",
        summary: "Zwei Termine",
        content: { format: "markdown", content: "# Termine\n- 10:00 Zahnarzt" },
      },
    });
    const post = await call(ctx.app, {
      method: "POST",
      path: "/v1/posts",
      json: { from: "Reports", body: "Die Woche ist da." },
    });
    const { conversationId } = (await post.json()) as { conversationId: string };
    ctx.clock.advance(1000);

    const body = await started(ctx, { ...WEBSOCKET, conversationId });

    expect(body.conversationId).toBe(conversationId);
    const instructions = ctx.fake?.created[0]?.instructions ?? "";
    expect(instructions).toContain("### Heute (gerade eben)");
    expect(instructions).toContain("10:00 Zahnarzt");
    expect(instructions).toContain("Reports: Die Woche ist da.");
    // The call joins the conversation as one more entry.
    const entry = await thread(ctx, conversationId);
    expect(entry.memos.map((memo) => memo.kind ?? null)).toEqual([null, "call"]);
  });

  it("titles the conversation it begins with the word for a call, not with its running state", async () => {
    const ctx = setup();
    const body = await started(ctx);
    await end(ctx, body.id);

    expect((await thread(ctx, body.conversationId)).thread.title).toBe("Anruf");
  });

  it("is no memo of the owner for /v1/stats", async () => {
    const ctx = setup();
    const body = await started(ctx);
    await end(ctx, body.id);
    const stats = (await (await call(ctx.app, { path: "/v1/stats" })).json()) as {
      perDay: unknown[];
      costPerKind: unknown[];
    };

    expect(stats.perDay).toEqual([]);
    expect(stats.costPerKind).toEqual([]);
  });

  it("is 404 for an unknown conversation and creates nothing", async () => {
    const ctx = setup();
    const res = await start(ctx, { ...WEBSOCKET, conversationId: "missing" });

    expect(res.status).toBe(404);
    expect(ctx.fake?.created).toHaveLength(0);
  });

  it("allows one call at a time", async () => {
    const ctx = setup();
    const first = await started(ctx);
    const second = await start(ctx);

    expect(second.status).toBe(409);
    expect(((await second.json()) as { message: string }).message).toContain("already running");
    expect(ctx.fake?.created).toHaveLength(1);
    await end(ctx, first.id);
    expect((await start(ctx)).status).toBe(201);
  });

  it("refuses a body with both or neither of offer and transport", async () => {
    const ctx = setup();
    expect((await start(ctx, { offer: "v=0", ...WEBSOCKET })).status).toBe(400);
    expect((await start(ctx, {})).status).toBe(400);
    expect((await start(ctx, { ...WEBSOCKET, extra: 1 })).status).toBe(400);
    expect(ctx.fake?.created).toHaveLength(0);
  });

  it("answers 503 without a door, and when the door fails or is busy", async () => {
    expect((await start(setup({ live: false }))).status).toBe(503);
    const down = setup({
      live: fakeLiveDoor({ failCreate: new LiveDoorError("unavailable", "down") }),
    });
    expect((await start(down)).status).toBe(503);
    const busy = setup({ live: fakeLiveDoor({ failCreate: new LiveDoorError("busy", "taken") }) });
    expect((await start(busy)).status).toBe(409);
    const refused = setup({
      live: fakeLiveDoor({ failCreate: new LiveDoorError("rejected", "bad offer") }),
    });
    expect((await start(refused, { offer: "x" })).status).toBe(400);
  });

  it("closes the session and leaves no call behind when the sideband cannot open", async () => {
    const ctx = setup({
      live: fakeLiveDoor({ failAttach: new LiveDoorError("sideband", "no sideband") }),
    });
    const res = await start(ctx);

    expect(res.status).toBe(503);
    expect(ctx.fake?.closed).toEqual(["live_fake_1"]);
    expect(ctx.store.listMemos({ limit: 10 }).memos).toEqual([]);
    // The server is free for the next call.
    ctx.live?.created.splice(0);
    expect(ctx.calls.liveCount()).toBe(0);
  });

  it("needs a device token", async () => {
    const ctx = setup();
    const res = await ctx.app.handle(
      new Request("http://iris.test/v1/calls", { method: "POST", body: "{}" }),
    );
    expect(res.status).toBe(401);
  });
});

describe("a delegation", () => {
  it("becomes one Hermes turn in the call's conversation and its result is returned once", async () => {
    const ctx = setup();
    const body = await started(ctx);
    hear(ctx, "Wie wird das ");
    hear(ctx, "Wetter morgen?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the Hermes turn");

    const turn = ctx.hermes.calls()[0];
    expect(turn).toMatchObject({
      mode: "call",
      transcript: "Wie wird das Wetter morgen?",
      threadId: body.conversationId,
      openSession: true,
    });
    expect(turn?.preface).toContain("## Das Telefongespräch bisher");
    expect(turn?.preface).toContain("Er: Wie wird das Wetter morgen?");

    ctx.hermes.gates[0]?.release(
      'Morgen regnet es bis neun.\n\n```iris\n{"kind":"answer","headline":"Wetter"}\n```',
    );
    await until(
      () => contents(commentaries(ctx, "d1")).some((c) => c.includes("regnet")),
      "the result",
    );
    await ctx.runner.idle();

    const results = contents(commentaries(ctx, "d1")).filter((c) => c.includes("regnet"));
    expect(results).toHaveLength(1);
    expect(results[0]).toContain("Morgen regnet es bis neun.");
    // The call's own speech and the turn are one conversation: a push for the turn would say it twice.
    const entry = await thread(ctx, body.conversationId);
    expect(entry.messages.map((m) => [m.role, m.content])).toEqual([
      ["user", "Wie wird das Wetter morgen?"],
      ["user", "Wie wird das Wetter morgen?"],
      ["assistant", expect.stringContaining("Morgen regnet es bis neun.")],
    ]);
    expect(ctx.pushes.calls).toHaveLength(0);
  });

  it("forwards Hermes's steps as silent progress, never as something to say", async () => {
    const ctx = setup({ steps: ["Looking at the calendar", "Reading mail"] });
    await started(ctx);
    hear(ctx, "Was steht an?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the Hermes turn");
    await until(() => thoughts(ctx).length === 2, "two progress lines");

    expect(thoughts(ctx)).toEqual([
      {
        type: "session.thinking.append",
        delegation_id: "d1",
        content: "Looking at the calendar",
      },
      { type: "session.thinking.append", delegation_id: "d1", content: "Reading mail" },
    ]);
  });

  it("stores a fence of the reply as an artifact of the conversation and says so", async () => {
    const ctx = setup();
    const body = await started(ctx);
    hear(ctx, "Wie steht die Fabrik?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the Hermes turn");
    ctx.hermes.gates[0]?.release(
      'Die Fabrik läuft.\n\n```iris-show\n{"type":"stat","items":[{"label":"Offen","value":3}]}\n```',
    );
    await until(() => commentaries(ctx, "d1").length === 1, "the result");

    const [result] = contents(commentaries(ctx, "d1"));
    expect(result).toContain("Die Fabrik läuft.");
    expect(result).toContain("im Gespräch");
    expect(result).not.toContain("iris-show");
    await ctx.runner.idle();
    const entry = await thread(ctx, body.conversationId);
    const turn = entry.memos.find((memo) => memo.kind !== "call");
    expect(turn?.replyArtifacts).toEqual([expect.objectContaining({ kind: "show" })]);
  });

  it("queues a second task while one runs, announces it and returns each result once, in order", async () => {
    const timer = fakeTimer();
    const ctx = setup({ steps: [], timer });
    await started(ctx);
    hear(ctx, "Was steht an?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    timer.advance(10_001);
    hear(ctx, "Und die Mails?");
    delegate(ctx, "d2");
    await until(() => thoughts(ctx, "d2").length === 1, "the announcement");

    expect(contents(thoughts(ctx, "d2"))[0]).toContain("kommt danach dran");
    expect(commentaries(ctx)).toEqual([]);
    expect(ctx.hermes.gates).toHaveLength(1);
    expect(ctx.hermes.stopped).toEqual([]);

    ctx.hermes.gates[0]?.release("Zwei Termine.");
    await until(() => ctx.hermes.gates.length === 2, "the second turn");
    expect(ctx.hermes.calls()[1]?.transcript).toBe("Und die Mails?");
    expect(contents(thoughts(ctx, "d2")).some((c) => c.includes("läuft jetzt"))).toBe(true);
    ctx.hermes.gates[1]?.release("Keine neuen Mails.");
    await until(
      () => contents(commentaries(ctx, "d2")).some((c) => c.includes("Keine neuen Mails")),
      "the second result",
    );

    expect(contents(commentaries(ctx, "d1"))).toEqual(["Zwei Termine."]);
    expect(
      contents(commentaries(ctx, "d2")).filter((c) => c.includes("Keine neuen Mails")),
    ).toHaveLength(1);
  });

  it("counts the open requests in call.updated: a rise per request taken, 0 once answered", async () => {
    const timer = fakeTimer();
    const ctx = setup({ steps: [], timer });
    const counts: number[] = [];
    ctx.calls.subscribe((event) => {
      if (event.tasks !== counts.at(-1)) counts.push(event.tasks);
    });
    await started(ctx);
    hear(ctx, "Was steht an?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    // Past the join window: a request of its own.
    timer.advance(10_001);
    hear(ctx, "Und die Mails?");
    delegate(ctx, "d2");
    await until(() => counts.at(-1) === 2, "the second request");
    ctx.hermes.gates[0]?.release("Zwei Termine.");
    await until(() => ctx.hermes.gates.length === 2, "the second turn");
    ctx.hermes.gates[1]?.release("Keine neuen Mails.");
    await until(() => counts.at(-1) === 0, "both answered");

    expect(counts).toEqual([0, 1, 2, 1, 0]);
  });

  it("tells a reconnecting event stream where the live call stands", async () => {
    const ctx = setup({ steps: [] });
    await started(ctx);
    hear(ctx, "Was steht an?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the turn");

    const res = await call(ctx.app, { path: "/v1/events" });
    const reader = (res.body as ReadableStream<Uint8Array>).getReader();
    let text = "";
    while (!text.includes("call.updated")) {
      text += new TextDecoder().decode((await reader.read()).value);
    }
    await reader.cancel();

    expect(text.startsWith("event: ready")).toBe(true);
    expect(text).toContain('"tasks":1');
  });

  it("counts a joined request once", async () => {
    const ctx = setup({ steps: [] });
    const counts: number[] = [];
    ctx.calls.subscribe((event) => {
      if (event.tasks !== counts.at(-1)) counts.push(event.tasks);
    });
    await started(ctx);
    hear(ctx, "Schau in die Fabrik, was denn");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the half task");
    hear(ctx, " haben wir noch offen?");
    delegate(ctx, "d2");
    await until(() => ctx.hermes.gates.length === 2, "the joined task");
    ctx.hermes.gates[1]?.release("Drei.");
    await until(() => counts.at(-1) === 0, "the answer");

    expect(counts).toEqual([0, 1, 0]);
  });

  it("drops a request that could not be started from the count", async () => {
    const ctx = setup({ steps: [] });
    const counts: number[] = [];
    ctx.calls.subscribe((event) => {
      if (event.tasks !== counts.at(-1)) counts.push(event.tasks);
    });
    await started(ctx);
    ctx.db.run("DROP TABLE call_tasks");
    hear(ctx, "Was steht heute an?");
    delegate(ctx, "d1");
    await until(() => counts.length === 3, "the count to fall");

    expect(counts).toEqual([0, 1, 0]);
  });

  it("joins the rest of a half sentence to its task: one task with both texts", async () => {
    const ctx = setup({ steps: [] });
    await started(ctx);
    hear(ctx, "Schau bitte in die Fabrik, was denn");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    hear(ctx, " haben wir noch offen?");
    delegate(ctx, "d2");
    await until(() => ctx.hermes.gates.length === 2, "the joined turn");

    expect(ctx.hermes.stopped).toEqual([ctx.hermes.calls()[0]?.memoId ?? ""]);
    expect(ctx.hermes.calls()[1]?.transcript).toBe(
      "Schau bitte in die Fabrik, was denn haben wir noch offen?",
    );
    ctx.hermes.gates[1]?.release("Drei sind offen.");
    await until(() => commentaries(ctx, "d2").length === 1, "the result");
    await ctx.runner.idle();
    expect(contents(commentaries(ctx))).toEqual(["Drei sind offen."]);
  });

  it("joins words said after the task was taken to the task delegated a moment ago", async () => {
    const ctx = setup({ steps: [] });
    await started(ctx);
    hear(ctx, "Schau bitte in die Software Factory");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    hear(ctx, " wie viele Issues haben wir noch");
    delegate(ctx, "d2");
    await until(() => ctx.hermes.gates.length === 2, "the joined turn");

    expect(ctx.hermes.stopped).toEqual([ctx.hermes.calls()[0]?.memoId ?? ""]);
    expect(ctx.hermes.calls()[1]?.transcript).toBe(
      "Schau bitte in die Software Factory wie viele Issues haben wir noch",
    );
  });

  it("joins a task that ends on `was` to the rest that begins with `denn`", async () => {
    const ctx = setup({ steps: [] });
    await started(ctx);
    hear(ctx, "Schau erst mal bitte jetzt in die Software Factory, was");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    hear(ctx, " denn wie viele Issues haben wir denn noch gequeued");
    delegate(ctx, "d2");
    await until(() => ctx.hermes.gates.length === 2, "the joined turn");

    expect(ctx.hermes.stopped).toEqual([ctx.hermes.calls()[0]?.memoId ?? ""]);
    expect(ctx.hermes.calls()[1]?.transcript).toBe(
      "Schau erst mal bitte jetzt in die Software Factory, was denn wie viele Issues haben wir denn noch gequeued",
    );
  });

  it("makes one task of a request said in three pieces with pauses, holding all of them", async () => {
    const timer = fakeTimer();
    const ctx = setup({ steps: [], timer });
    await started(ctx);
    hear(ctx, "Leg einen Termin an.");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    timer.advance(1_300);
    hear(ctx, " Am Freitag um drei?");
    delegate(ctx, "d2");
    await until(() => ctx.hermes.gates.length === 2, "the second turn");
    timer.advance(2_500);
    hear(ctx, "Mit dem Titel Blumen gießen");
    delegate(ctx, "d3");
    await until(() => ctx.hermes.gates.length === 3, "the third turn");

    expect(ctx.hermes.calls()[2]?.transcript).toBe(
      "Leg einen Termin an. Am Freitag um drei? Mit dem Titel Blumen gießen",
    );
    expect(ctx.hermes.stopped).toEqual(
      ctx.hermes
        .calls()
        .slice(0, 2)
        .map((params) => params.memoId),
    );
    ctx.hermes.gates[2]?.release("Steht drin.");
    await until(() => commentaries(ctx, "d3").length === 1, "the result");
    await ctx.runner.idle();
    expect(contents(commentaries(ctx))).toEqual(["Steht drin."]);
  });

  it("joins words that began within the window, however long they went on", async () => {
    const timer = fakeTimer();
    const ctx = setup({ steps: [], timer });
    await started(ctx);
    hear(ctx, "Was steht heute an?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    timer.advance(9_000);
    hear(ctx, "Und die Mails");
    timer.advance(5_000);
    hear(ctx, " von gestern?");
    delegate(ctx, "d2");
    await until(() => ctx.hermes.gates.length === 2, "the joined turn");

    expect(ctx.hermes.calls()[1]?.transcript).toBe(
      "Was steht heute an? Und die Mails von gestern?",
    );
  });

  it("stops a turn that has only looked things up, to run it again with the addition", async () => {
    const ctx = setup({ reads: true });
    await started(ctx);
    hear(ctx, "Such nach Gartenscheren.");
    delegate(ctx, "d1");
    await until(() => thoughts(ctx, "d1").length === 1, "the step");
    hear(ctx, " Die günstigen.");
    delegate(ctx, "d2");
    await until(() => ctx.hermes.gates.length === 2, "the joined turn");

    expect(ctx.hermes.stopped).toEqual([ctx.hermes.calls()[0]?.memoId ?? ""]);
  });

  it("does not run a turn that may have acted again: it finishes and the addition comes after", async () => {
    const ctx = setup();
    await started(ctx);
    hear(ctx, "Trag Blumen gießen ein.");
    delegate(ctx, "d1");
    await until(() => thoughts(ctx, "d1").length === 1, "the step");
    hear(ctx, " Und auch düngen.");
    delegate(ctx, "d2");
    await until(() => thoughts(ctx, "d2").length === 1, "the announcement");
    ctx.hermes.gates[0]?.release("Eingetragen.");
    await until(() => ctx.hermes.gates.length === 2, "the second turn");
    ctx.hermes.gates[1]?.release("Auch eingetragen.");
    await until(() => commentaries(ctx, "d2").length === 1, "the second result");

    expect(ctx.hermes.stopped).toEqual([]);
    expect(ctx.hermes.calls()[1]?.transcript).toBe("Und auch düngen.");
    expect(contents(commentaries(ctx))).toEqual(["Eingetragen.", "Auch eingetragen."]);
  });

  it("measures the window from the request's words, not from a filler before them", async () => {
    const timer = fakeTimer();
    const ctx = setup({ steps: [], timer });
    await started(ctx);
    hear(ctx, "Was steht heute an?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    timer.advance(5_000);
    hear(ctx, "Und");
    delegate(ctx, "d2");
    timer.advance(75_000);
    hear(ctx, "was ist mit den Mails?");
    delegate(ctx, "d3");
    await until(() => thoughts(ctx, "d3").length === 1, "the announcement");

    expect(ctx.hermes.stopped).toEqual([]);
    expect(ctx.hermes.gates).toHaveLength(1);
  });

  it("takes a request after the answer was spoken as a task of its own", async () => {
    const ctx = setup({ steps: [] });
    await started(ctx);
    hear(ctx, "Was steht heute an?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    ctx.hermes.gates[0]?.release("Zwei Termine.");
    await until(() => commentaries(ctx, "d1").length === 1, "the answer");
    hear(ctx, "Und morgen?");
    delegate(ctx, "d2");
    await until(() => ctx.hermes.gates.length === 2, "the second turn");

    expect(ctx.hermes.calls()[1]?.transcript).toBe("Und morgen?");
    expect(ctx.hermes.stopped).toEqual([]);
  });

  it("asks Hermes again when a stop fails", async () => {
    const ctx = setup({ steps: [] });
    await started(ctx);
    ctx.hermes.flaky.stops = 1;
    hear(ctx, "Schau in die Fabrik, was denn");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    hear(ctx, " haben wir noch offen?");
    delegate(ctx, "d2");
    await until(() => ctx.hermes.gates.length === 2, "the joined turn");

    expect(ctx.hermes.stopped).toEqual([ctx.hermes.calls()[0]?.memoId ?? ""]);
  });

  it("stops a half task that was still queued behind another turn of the thread once it starts", async () => {
    const ctx = setup({ steps: [] });
    const body = await started(ctx);
    ctx.memos.createTextMemo({
      id: crypto.randomUUID(),
      mode: "hermes",
      device: "phone",
      startedAt: new Date().toISOString(),
      text: "Fass die Notiz zusammen.",
      threadId: body.conversationId,
    });
    await until(() => ctx.hermes.gates.length === 1, "the turn ahead");
    hear(ctx, "Schau in die Fabrik, was denn");
    delegate(ctx, "d1");
    hear(ctx, " haben wir noch offen?");
    delegate(ctx, "d2");
    await Bun.sleep(20);
    ctx.hermes.gates[0]?.release("Fertig.");
    await until(() => ctx.hermes.gates.length === 3, "the joined turn");

    expect(ctx.hermes.stopped).toEqual([ctx.hermes.calls()[1]?.memoId ?? ""]);
    expect(ctx.hermes.calls()[2]?.transcript).toBe(
      "Schau in die Fabrik, was denn haben wir noch offen?",
    );
  });

  it("joins the rest to a half sentence still waiting behind another task", async () => {
    const timer = fakeTimer();
    const ctx = setup({ steps: [], timer });
    await started(ctx);
    hear(ctx, "Was steht an?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    timer.advance(10_001);
    hear(ctx, "Und schau, ob die Mails und");
    delegate(ctx, "d2");
    hear(ctx, " die Termine da sind.");
    delegate(ctx, "d3");
    ctx.hermes.gates[0]?.release("Zwei Termine.");
    await until(() => ctx.hermes.gates.length === 2, "the joined turn");

    expect(ctx.hermes.calls()[1]?.transcript).toBe(
      "Und schau, ob die Mails und die Termine da sind.",
    );
    expect(ctx.hermes.stopped).toEqual([]);
  });

  it("answers both of two whole questions asked further apart than the window, each in its turn", async () => {
    const timer = fakeTimer();
    const ctx = setup({ steps: [], timer });
    await started(ctx);
    hear(ctx, "Was steht heute in meinem Kalender");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    timer.advance(10_001);
    hear(ctx, "Und habe ich neue Mails");
    delegate(ctx, "d2");
    await until(() => thoughts(ctx, "d2").length === 1, "the announcement");
    ctx.hermes.gates[0]?.release("Zwei Termine.");
    await until(() => ctx.hermes.gates.length === 2, "the second turn");

    expect(ctx.hermes.calls()[1]?.transcript).toBe("Und habe ich neue Mails");
    expect(ctx.hermes.stopped).toEqual([]);
  });

  it("says nothing to a second delegation of a task that is already on its way", async () => {
    const ctx = setup({ steps: [] });
    await started(ctx);
    hear(ctx, "Was steht an?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the turn");
    delegate(ctx, "d2");
    await Bun.sleep(20);

    expect(commentaries(ctx, "d2")).toEqual([]);
    expect(ctx.hermes.gates).toHaveLength(1);
  });

  it("leaves what the voice already answered itself out of the next task, not what a filler followed", async () => {
    const ctx = setup({ steps: [] });
    await started(ctx);
    hear(ctx, "Was steht morgen an?");
    speak(
      ctx,
      "Morgen hast du um zehn das Daily, um elf das zweite Daily und am Abend die Feier in der Bar, das war alles.",
    );
    hear(ctx, "Und in einer Woche?");
    speak(ctx, "Ich schaue kurz nach.");
    hear(ctx, " Nur vormittags.");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the turn");
    expect(ctx.hermes.calls()[0]?.transcript).toBe("Und in einer Woche? Nur vormittags.");
  });

  it("keeps the request at the end of a long speech, cut at a word and marked, within 2,000 characters", async () => {
    const ctx = setup();
    await started(ctx);
    const filler = "Ich erzähle dir erst lange, was gestern war und warum. ";
    for (let i = 0; i < 60; i++) hear(ctx, filler);
    hear(ctx, "Schick Anna danach die Termine der Woche.");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the Hermes turn");

    const transcript = ctx.hermes.calls()[0]?.transcript ?? "";
    expect(transcript.length).toBeLessThanOrEqual(2000);
    expect(transcript.startsWith("… ")).toBe(true);
    expect(transcript.endsWith("Schick Anna danach die Termine der Woche.")).toBe(true);
  });

  it("says a progress line once when Hermes repeats it", async () => {
    const ctx = setup({
      steps: ["Looking at the calendar", "Looking at the calendar", "Reading mail"],
    });
    await started(ctx);
    hear(ctx, "Was steht an?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the Hermes turn");
    await until(() => thoughts(ctx).length === 2, "two progress lines");

    expect(contents(thoughts(ctx))).toEqual(["Looking at the calendar", "Reading mail"]);
  });

  it("holds a progress line back for the gap after the one before it", async () => {
    const ctx = setup({
      steps: ["Looking at the calendar", "Reading mail"],
      progressGapMs: 60_000,
    });
    await started(ctx);
    hear(ctx, "Was steht an?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the Hermes turn");
    await until(() => thoughts(ctx).length === 1, "the first progress line");

    expect(thoughts(ctx)).toEqual([
      {
        type: "session.thinking.append",
        delegation_id: "d1",
        content: "Looking at the calendar",
      },
    ]);
  });

  it("puts the last words of a question in the task when they arrive after the delegation", async () => {
    const timer = fakeTimer();
    const ctx = setup({ settleMs: 80, timer });
    await started(ctx);
    hear(ctx, "Was steht morgen ");
    delegate(ctx, "d1");
    // Each part comes within the settle time of the one before it, the last one well past it after the event.
    for (const part of ["in meinem Kalender, ", "und wann beginnt ", "der erste Termin?"]) {
      timer.advance(50);
      hear(ctx, part);
    }
    timer.advance(80);
    await until(() => ctx.hermes.gates.length === 1, "the Hermes turn");

    expect(ctx.hermes.calls()[0]?.transcript).toBe(
      "Was steht morgen in meinem Kalender, und wann beginnt der erste Termin?",
    );
  });

  it("takes the caller's words that arrive after the delegation, within the settle window", async () => {
    const ctx = setup({ settleMs: 50 });
    await started(ctx);
    hear(ctx, "Wie wird das ");
    delegate(ctx, "d1");
    hear(ctx, "Wetter morgen?");
    await until(() => ctx.hermes.gates.length === 1, "the Hermes turn");

    expect(ctx.hermes.calls()[0]?.transcript).toBe("Wie wird das Wetter morgen?");
  });

  it("asks the caller to repeat a task that never reached the server", async () => {
    const ctx = setup();
    await started(ctx);
    delegate(ctx, "d1");
    await until(() => commentaries(ctx, "d1").length === 1, "the answer");

    expect(contents(commentaries(ctx, "d1"))[0]).toContain("noch einmal");
    expect(ctx.hermes.gates).toHaveLength(0);
  });

  it("tells the voice model when Hermes fails", async () => {
    const ctx = setup();
    await started(ctx);
    hear(ctx, "Mach etwas.");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the turn");
    ctx.hermes.gates[0]?.fail(new Error("hermes down"));
    await until(() => commentaries(ctx, "d1").length === 1, "the failure");

    expect(contents(commentaries(ctx, "d1")).at(-1)).toContain("nicht erledigen");
  });

  it("ignores a delegation that is not the client's", async () => {
    const ctx = setup();
    await started(ctx);
    hear(ctx, "Frage");
    ctx.fake?.emit({
      type: "session.delegation.created",
      delegation: { id: "d1", type: "delegation", target: "responses" },
    });
    await Bun.sleep(20);

    expect(ctx.hermes.gates).toHaveLength(0);
    expect(ctx.fake?.sent).toEqual([]);
  });
});

describe("not talking over the caller", () => {
  it("says nothing of the server's from his first word to the settled end of his turn", async () => {
    const timer = fakeTimer();
    const ctx = setup({ steps: [], timer, holdMs: 3_000 });
    await started(ctx);
    hear(ctx, "Wie voll ist der Schuppen, ähm,");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the first turn");
    // A clause added while the task runs, with pauses to think in it.
    timer.advance(1_000);
    hear(ctx, " Und ähm");
    timer.advance(2_500);
    hear(ctx, " ich wollte noch wissen, was");
    ctx.hermes.gates[0]?.release("Halb voll.");
    await ctx.runner.idle();
    await Bun.sleep(20);
    timer.advance(3_000);
    hear(ctx, " der Rasenmäher macht");
    delegate(ctx, "d2");
    timer.advance(2_900);
    expect(commentaries(ctx)).toEqual([]);

    timer.advance(100);
    await until(() => commentaries(ctx).length > 0, "the result once he is quiet");
    expect(contents(commentaries(ctx))).toContain("Halb voll.");
  });

  it("pushes a result it was still holding when he hung up", async () => {
    const timer = fakeTimer();
    const ctx = setup({ steps: [], timer, holdMs: 3_000 });
    const body = await started(ctx);
    hear(ctx, "Wie voll ist der Schuppen?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the turn");
    ctx.hermes.gates[0]?.release("Halb voll.");
    await ctx.runner.idle();
    expect(ctx.pushes.calls).toEqual([]);

    await end(ctx, body.id);
    await ctx.calls.idle();
    expect(commentaries(ctx)).toEqual([]);
    expect(ctx.pushes.calls).toHaveLength(1);
  });

  it("starts no task for a turn of only fillers and puts them in front of the next", async () => {
    const ctx = setup({ steps: [] });
    await started(ctx);
    hear(ctx, "Ähm, und also");
    delegate(ctx, "d1");
    await Bun.sleep(20);
    expect(ctx.hermes.gates).toHaveLength(0);
    expect(commentaries(ctx)).toEqual([]);

    hear(ctx, " wie voll ist der Schuppen?");
    delegate(ctx, "d2");
    await until(() => ctx.hermes.gates.length === 1, "the turn");
    expect(ctx.hermes.calls()[0]?.transcript).toBe("Ähm, und also wie voll ist der Schuppen?");
  });

  it("cancels the provider's own acknowledgement of a delegation", async () => {
    const ctx = setup({ steps: [] });
    await started(ctx);
    hear(ctx, "Wie voll ist der Schuppen?");
    delegate(ctx, "d1");
    expect(ctx.fake?.sent[0]).toEqual({
      type: "session.thinking.append",
      delegation_id: "d1",
      content: "",
    });
  });
});

describe("the call's speech", () => {
  it("is stored as messages of the conversation, owner and voice, in order", async () => {
    const ctx = setup();
    const body = await started(ctx);
    ctx.clock.advance(1000);
    hear(ctx, "Hallo ");
    hear(ctx, "Hermes.");
    speak(ctx, "Hallo, ");
    speak(ctx, "wie kann ich helfen?");
    ctx.clock.advance(1000);
    hear(ctx, "Danke, nichts.");
    await end(ctx, body.id);

    expect((await detail(ctx, body.id)).messages).toEqual([
      expect.objectContaining({ role: "owner", content: "Hallo Hermes." }),
      expect.objectContaining({ role: "voice", content: "Hallo, wie kann ich helfen?" }),
      expect.objectContaining({ role: "owner", content: "Danke, nichts." }),
    ]);
    // Afterwards it reads as a chat: the owner as user, the voice as assistant.
    expect(
      (await thread(ctx, body.conversationId)).messages.map((m) => [m.role, m.memoId]),
    ).toEqual([
      ["user", body.id],
      ["assistant", body.id],
      ["user", body.id],
    ]);
  });

  it("is stored once the speaker pauses, while the call goes on", async () => {
    const ctx = setup({ flushMs: 10 });
    const body = await started(ctx);
    hear(ctx, "Hallo ");
    hear(ctx, "Hermes.");
    await until(() => ctx.calls.get(body.id).messages.length === 1, "the pause");

    expect(ctx.calls.get(body.id).messages).toEqual([
      expect.objectContaining({ role: "owner", content: "Hallo Hermes." }),
    ]);
    expect(ctx.calls.get(body.id).call.state).toBe("live");
  });

  it("is placed among the turns of the conversation by time", async () => {
    const ctx = setup({ steps: [] });
    const body = await started(ctx);
    hear(ctx, "Erste Frage");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the turn");
    ctx.clock.advance(1000);
    ctx.hermes.gates[0]?.release("Erste Antwort.");
    await until(() => commentaries(ctx, "d1").length === 1, "the result");
    ctx.clock.advance(1000);
    speak(ctx, "Das war die Antwort.");
    await end(ctx, body.id);

    expect((await thread(ctx, body.conversationId)).messages.map((m) => m.content)).toEqual([
      "Erste Frage",
      "Erste Frage",
      "Erste Antwort.",
      "Das war die Antwort.",
    ]);
  });
});

describe("the end of a call", () => {
  it("is the caller's hang-up: the door closes, the entry says how long, repeating changes nothing", async () => {
    const ctx = setup({ live: fakeLiveDoor({ echo: false, closeSeconds: 135 }) });
    const body = await started(ctx);
    const events: unknown[] = [];
    ctx.calls.subscribe((event) => events.push(event));

    const first = await end(ctx, body.id);
    const again = await end(ctx, body.id);

    expect(first.status).toBe(200);
    expect(await first.json()).toMatchObject({
      id: body.id,
      state: "ended",
      reason: "client",
      seconds: 135,
    });
    expect(((await again.json()) as CallBody).endedAt).not.toBeNull();
    expect(ctx.fake?.closed).toEqual(["live_fake_1"]);
    const entry = await thread(ctx, body.conversationId);
    expect(entry.memos[0]?.summary?.headline).toBe("Anruf, 2:15 Min.");
    expect(events).toEqual([
      { id: body.id, state: "ended", reason: "client", activity: null, tasks: 0 },
    ]);
    expect(ctx.calls.liveCount()).toBe(0);
    expect((await end(ctx, "missing")).status).toBe(404);
  });

  it.each([
    ["max_duration", "max_duration"],
    ["idle", "idle"],
    ["provider", "provider"],
    ["something-new", "error"],
  ])("follows the door's cap: %s ends the call as %s", async (doorReason, reason) => {
    const ctx = setup();
    const body = await started(ctx);
    ctx.fake?.emit({
      type: "session.closed",
      usage: { seconds: 1800 },
      agw: { reason: doorReason },
    });
    await until(() => ctx.calls.liveCount() === 0, "the end");

    expect((await detail(ctx, body.id)).call).toMatchObject({ state: "ended", reason });
    expect(ctx.fake?.closed).toEqual(["live_fake_1"]);
  });

  it("is the loss of the sideband, with the length of the clock when the door has none", async () => {
    const ctx = setup();
    const body = await started(ctx);
    ctx.clock.advance(90_000);
    ctx.fake?.dropSideband();
    await until(() => ctx.calls.liveCount() === 0, "the end");

    expect((await detail(ctx, body.id)).call).toMatchObject({
      state: "ended",
      reason: "sideband_lost",
      seconds: 90,
    });
  });

  it("lets a Hermes turn still running finish: its reply lands in the conversation with a push", async () => {
    const ctx = setup();
    const body = await started(ctx);
    hear(ctx, "Was steht an?");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the turn");

    await end(ctx, body.id);
    ctx.hermes.gates[0]?.release("Zwei Termine.");
    await ctx.runner.idle();

    // Nothing is said to the voice model once the call is over, and the reply is announced like any turn.
    expect(commentaries(ctx, "d1")).toEqual([]);
    const entry = await thread(ctx, body.conversationId);
    expect(entry.messages.at(-1)).toMatchObject({ role: "assistant", content: "Zwei Termine." });
    expect(ctx.pushes.calls).toHaveLength(1);
  });

  it("drops a task that was still queued at the hang-up", async () => {
    const timer = fakeTimer();
    const ctx = setup({ steps: [], timer });
    const body = await started(ctx);
    hear(ctx, "Erstens");
    delegate(ctx, "d1");
    await until(() => ctx.hermes.gates.length === 1, "the turn");
    timer.advance(10_001);
    hear(ctx, "Zweitens");
    delegate(ctx, "d2");
    await until(() => thoughts(ctx, "d2").length === 1, "the announcement");
    await end(ctx, body.id);
    ctx.hermes.gates[0]?.release("Eins.");
    await ctx.runner.idle();
    await ctx.calls.idle();

    expect(ctx.hermes.gates).toHaveLength(1);
  });

  it("ends the live call when the server drains and closes one an earlier process left", async () => {
    const ctx = setup();
    const body = await started(ctx);
    await ctx.calls.stop();
    expect((await detail(ctx, body.id)).call.reason).toBe("shutdown");

    // A crash left a call live in the record.
    const stale = ctx.store.getMemo(body.id);
    expect(stale).not.toBeNull();
    ctx.db
      .query("UPDATE calls SET state = 'live', reason = NULL, seconds = NULL WHERE memo_id = ?")
      .run(body.id);
    await ctx.calls.recover();
    expect((await detail(ctx, body.id)).call).toMatchObject({ state: "ended", reason: "shutdown" });
  });
});

describe("a purged conversation", () => {
  it("takes the call's rows with it", async () => {
    const ctx = setup();
    const body = await started(ctx);
    hear(ctx, "Hallo");
    await end(ctx, body.id);
    ctx.store.markDeleted({ id: body.id, at: ctx.clock.now().toISOString() });
    expect(ctx.store.purge(body.id)).toBe(true);

    const rows = (table: string) =>
      ctx.db.query<{ n: number }, []>(`SELECT count(*) AS n FROM ${table}`).get()?.n;
    expect([rows("calls"), rows("call_messages"), rows("call_tasks")]).toEqual([0, 0, 0]);
    expect((await call(ctx.app, { path: `/v1/calls/${body.id}` })).status).toBe(404);
  });
});

describe("GET /v1/calls/:id", () => {
  it("is 404 for an unknown call", async () => {
    const ctx = setup();
    expect((await call(ctx.app, { path: "/v1/calls/missing" })).status).toBe(404);
  });
});

describe("GET /v1/events", () => {
  it("carries call.updated for a call, its progress line and its end", async () => {
    const ctx = setup();
    const res = await call(ctx.app, { path: "/v1/events" });
    const reader = (res.body as ReadableStream<Uint8Array>).getReader();
    const decoder = new TextDecoder();
    let text = "";
    const pump = (async () => {
      for (;;) {
        const part = await reader.read();
        if (part.done) return;
        text += decoder.decode(part.value);
      }
    })();

    const body = await started(ctx);
    hear(ctx, "Was steht an?");
    delegate(ctx, "d1");
    await until(() => text.includes("Looking at the calendar"), "the progress line");
    await end(ctx, body.id);
    await until(() => text.includes('"state":"ended"'), "the end");
    await reader.cancel();
    await pump;

    const updates = [...text.matchAll(/event: call\.updated\ndata: (.+)\n/g)].map((m) =>
      JSON.parse(m[1] ?? "{}"),
    );
    expect(updates[0]).toEqual({
      id: body.id,
      state: "live",
      reason: null,
      activity: null,
      tasks: 0,
    });
    expect(updates).toContainEqual({
      id: body.id,
      state: "live",
      reason: null,
      activity: "Looking at the calendar",
      tasks: 1,
    });
    expect(updates.at(-1)).toEqual({
      id: body.id,
      state: "ended",
      reason: "client",
      activity: null,
      tasks: 0,
    });
  });
});

describe("how calm and how fast a call was", () => {
  const timed = (ctx: Setup, side: "input" | "output", delta: string, from: number, to: number) =>
    ctx.fake?.emit({
      type: `session.${side}_transcript.delta`,
      delta,
      start_ms: from,
      end_ms: to,
    });

  it("counts one talk-over with its overlap and the time to the result", async () => {
    const ctx = setup({ holdMs: 0, settleMs: 0, steps: [] });
    const body = await started(ctx);
    timed(ctx, "input", " Schau bitte", 1000, 1600);
    // The voice begins in his pause of 900 ms and he goes on while it still speaks: 300 ms of both.
    timed(ctx, "output", " Moment", 1800, 2800);
    timed(ctx, "input", " in die Factory.", 2500, 3400);
    delegate(ctx, "deleg_1");
    await until(() => (ctx.hermes.gates.length === 1 ? true : undefined), "the Hermes turn");
    ctx.hermes.gates[0]?.release("Drei Issues warten.");
    await until(() => (commentaries(ctx).length === 1 ? true : undefined), "the result");
    // A filler still running is not the result's first word; the one after the acknowledgement is.
    timed(ctx, "output", " Ich schaue.", 4000, 4400);
    // The result's first word may overtake the acknowledgement of its commentary.
    timed(ctx, "output", " Drei", 5400, 5600);
    ctx.fake?.emit({ type: "session.commentary.appended", start_ms: 5400, end_ms: 5600 });
    timed(ctx, "output", " Issues warten.", 5600, 6400);
    expect((await detail(ctx, body.id)).timing).toBeUndefined();
    await end(ctx, body.id);
    await ctx.calls.idle();

    const { timing } = await detail(ctx, body.id);
    expect(timing).toEqual({
      talkOvers: 1,
      overlapMs: 300,
      answers: [{ memoId: ctx.hermes.gates[0]?.params.memoId ?? "", ms: 2000 }],
    });
  });

  it("takes an answer to a finished turn for no talk-over", async () => {
    const ctx = setup();
    const body = await started(ctx);
    timed(ctx, "input", " Wie spät ist es?", 1000, 2000);
    // A blank delta after his last word is no speech, so a voice that begins with it is not over him.
    timed(ctx, "input", " ", 2000, 2200);
    timed(ctx, "output", " Kurz nach acht.", 2000, 3100);
    timed(ctx, "input", " Danke.", 6000, 6400);
    await end(ctx, body.id);

    expect((await detail(ctx, body.id)).timing).toEqual({
      talkOvers: 0,
      overlapMs: 0,
      answers: [],
    });
  });

  it("answers without the figures when a transcript carried no times", async () => {
    const ctx = setup();
    const body = await started(ctx);
    ctx.fake?.emit({ type: "session.input_transcript.delta", delta: "Hallo" });
    await end(ctx, body.id);

    expect(await detail(ctx, body.id)).not.toHaveProperty("timing");
  });
});

describe("the title of an ended call", () => {
  const TITLE = "Umzug der Blumentöpfe";

  /** A call in which the caller says `words`, ended and waited for. */
  async function ended(ctx: Setup, words: string | null, json = WEBSOCKET) {
    const body = await started(ctx, json);
    if (words !== null) hear(ctx, words);
    await end(ctx, body.id);
    await ctx.calls.idle();
    return body;
  }

  const listed = async (ctx: Setup, query = "") =>
    (await (await call(ctx.app, { path: `/v1/memos${query}` })).json()) as {
      items: { id: string; audioSeconds: number | null; summary: { headline: string } | null }[];
    };

  it("is its headline in the list, the conversation and the search, and clients are told", async () => {
    const titler = fakeSummarizer({ title: TITLE });
    const ctx = setup({ titler });
    const told: string[] = [];
    ctx.events.subscribe((event) => told.push(event.id));
    const body = await ended(ctx, "Wohin sollen die Blumentöpfe?");

    const [row] = (await listed(ctx)).items;
    expect(row).toMatchObject({ summary: { headline: TITLE }, audioSeconds: 0 });
    expect((await thread(ctx, body.conversationId)).thread.title).toBe(TITLE);
    expect((await listed(ctx, "?q=Blumen")).items.map((memo) => memo.id)).toEqual([body.id]);
    expect(titler.titleCalls).toHaveLength(1);
    expect(titler.titleCalls[0]?.text).toContain("Nutzer: Wohin sollen die Blumentöpfe?");
    expect(told).toContain(body.id);
  });

  it("is not asked for a call in which the caller said nothing", async () => {
    const titler = fakeSummarizer({ title: TITLE });
    const ctx = setup({ titler });
    const silent = await ended(ctx, null);
    const fillers = await ended(ctx, "Ähm.");

    expect(titler.titleCalls).toEqual([]);
    for (const body of [silent, fillers]) {
      expect((await thread(ctx, body.conversationId)).thread.title).toBe("Anruf");
    }
  });

  it("leaves the title of a conversation the call only joined", async () => {
    const ctx = setup({ titler: fakeSummarizer({ title: TITLE }) });
    const first = await ended(ctx, null);
    const second = await ended(ctx, "Noch etwas dazu.", {
      ...WEBSOCKET,
      conversationId: first.conversationId,
    } as typeof WEBSOCKET);

    const entry = await thread(ctx, first.conversationId);
    expect(entry.thread.title).toBe("Anruf");
    expect(entry.memos.map((memo) => memo.summary?.headline)).toEqual(["Anruf, 0:00 Min.", TITLE]);
    expect(second.conversationId).toBe(first.conversationId);
  });

  it("never holds up the hang-up", async () => {
    const answer = Promise.withResolvers<string>();
    const ctx = setup({ titler: { title: () => answer.promise } });
    const body = await started(ctx);
    hear(ctx, "Wohin sollen die Blumentöpfe?");

    expect((await end(ctx, body.id)).status).toBe(200);
    expect((await thread(ctx, body.conversationId)).thread.title).toBe("Anruf");
    answer.resolve(TITLE);
    await ctx.calls.idle();
    expect((await thread(ctx, body.conversationId)).thread.title).toBe(TITLE);
  });

  it("stays the length after a final failure, which no restart tries again", async () => {
    const titler = fakeSummarizer({ titleFailWith: new Error("no title") });
    const ctx = setup({ titler });
    const body = await ended(ctx, "Wohin sollen die Blumentöpfe?");
    await ctx.calls.recover();

    expect((await listed(ctx)).items[0]?.summary?.headline).toBe("Anruf, 0:00 Min.");
    expect((await thread(ctx, body.conversationId)).thread.title).toBe("Anruf");
    expect(titler.titleCalls).toHaveLength(1);
  });

  it("is asked for again at the next start after a passing failure, and then only once", async () => {
    let asked = 0;
    const ctx = setup({
      titler: {
        title: async () => {
          asked++;
          if (asked === 1) throw new TransientError("unreachable", "before_send");
          return TITLE;
        },
      },
    });
    const body = await ended(ctx, "Wohin sollen die Blumentöpfe?");
    expect((await thread(ctx, body.conversationId)).thread.title).toBe("Anruf");

    await ctx.calls.recover();
    await ctx.calls.recover();
    expect((await thread(ctx, body.conversationId)).thread.title).toBe(TITLE);
    expect(asked).toBe(2);
  });
});
