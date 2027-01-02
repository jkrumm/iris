import { describe, expect, it } from "bun:test";
import { createMemoEvents } from "../memo/events.js";
import { createMemoMedia } from "../memo/media.js";
import { MEMO_MODES, type Memo } from "../memo/memo.js";
import { createRunner } from "../memo/runner.js";
import {
  deferred,
  fakeAudio,
  seedMemo,
  testPresets,
  testStore,
  transition,
} from "../memo/test-support.js";
import {
  FAKE_META,
  fakeAssetStore,
  fakeCombiner,
  fakeDestination,
  fakeDiagramRenderer,
  fakeNotifier,
  fakeSpeechCache,
  fakeSummarizer,
  fakeTranscriber,
} from "../ports/fakes.js";
import { createReplyAssets, type ReplyAssets } from "../memo/reply-assets.js";
import type { MemoStore } from "../memo/store.js";
import { recorded } from "../telemetry/test-support.js";
import { withSpan } from "../telemetry/trace.js";
import { createStepHandlers } from "./steps.js";

type FakeDestination = ReturnType<typeof fakeDestination>;

function setup(
  options: {
    transcriber?: ReturnType<typeof fakeTranscriber>;
    /** `null` leaves the pipeline without Hermes: no `act` handler. */
    destination?: FakeDestination | null;
    notifier?: ReturnType<typeof fakeNotifier>;
    /** `null` leaves the pipeline without agw: `summarize` fails and is skipped. */
    summarizer?: Pick<
      ReturnType<typeof fakeSummarizer>,
      "calls" | "summarize" | "gist" | "title"
    > | null;
    replyAssets?: (store: MemoStore) => ReplyAssets;
    presets?: ReturnType<typeof testPresets>;
  } = {},
) {
  const { store, clock, db } = testStore();
  const audio = fakeAudio();
  const transcriber = options.transcriber ?? fakeTranscriber({ result: { costUsd: 0.02 } });
  const destination =
    options.destination ?? fakeDestination({ result: { usage: { turns: 1 }, costUsd: 0.1 } });
  const notifier = options.notifier ?? fakeNotifier();
  const summarizer =
    options.summarizer === null
      ? undefined
      : (options.summarizer ?? fakeSummarizer({ result: { costUsd: 0.001 } }));
  const handlers = createStepHandlers({
    store,
    audio,
    transcriber,
    ...(options.destination !== null && { destination }),
    summarizer,
    replyAssets: options.replyAssets?.(store),
    notifier,
    presets: options.presets,
  });
  const events = createMemoEvents();
  const runner = createRunner({ store, handlers, events, clock });
  return {
    store,
    db,
    audio,
    handlers,
    runner,
    events,
    transcriber,
    destination,
    summarizer,
    notifier,
  };
}

/** A Hermes that answers without the ```iris block: the delivery carries no `meta`. */
function metalessDestination(): FakeDestination {
  const calls: FakeDestination["calls"] = [];
  return {
    calls,
    stop: async () => "not_running",
    async deliver(params) {
      calls.push(params);
      return { ref: "session-1", replyText: "plain reply" };
    },
  };
}

function seedWithSegments(
  store: ReturnType<typeof testStore>["store"],
  indices: number[],
  segmentCount = indices.length,
) {
  const memo = seedMemo(store);
  for (const index of indices) {
    store.recordSegment({ id: memo.id, index, bytes: 1, sha256: `sha-${index}` });
  }
  store.markReceived({ id: memo.id, segmentCount });
  return store.getMemo(memo.id) as Memo;
}

describe("createStepHandlers", () => {
  it("registers a handler only for a provided port", () => {
    const { store } = testStore();
    const handlers = createStepHandlers({
      store,
      audio: fakeAudio(),
      transcriber: fakeTranscriber(),
      destination: fakeDestination(),
      notifier: fakeNotifier(),
    });
    expect(Object.keys(handlers).toSorted()).toEqual(["act", "notify", "summarize", "transcribe"]);
  });

  it("registers act only with a destination", () => {
    const { store } = testStore();
    const handlers = createStepHandlers({ store, audio: fakeAudio(), notifier: fakeNotifier() });
    expect(Object.keys(handlers).toSorted()).toEqual(["notify", "summarize"]);
  });
});

describe("transcribe", () => {
  it("passes the segment paths in ascending order and patches transcript and duration", async () => {
    const { store, handlers, transcriber } = setup();
    const memo = seedWithSegments(store, [2, 0, 1]);
    const result = await handlers.transcribe?.({ memo });

    expect(transcriber.calls[0]).toEqual({
      memoId: memo.id,
      segmentPaths: [0, 1, 2].map((n) => `/fake/${memo.id}/${n}.m4a`),
    });
    expect(result).toEqual({
      patch: { transcript: "hello iris", audioSeconds: 12.5 },
      usage: { audioSeconds: 12.5 },
      costUsd: 0.02,
    });
  });

  it("ignores a stray segment past the memo's segment count", async () => {
    const { store, handlers, transcriber } = setup();
    const memo = seedWithSegments(store, [0, 1, 5], 2);
    await handlers.transcribe?.({ memo });
    expect(transcriber.calls[0]?.segmentPaths).toEqual(
      [0, 1].map((n) => `/fake/${memo.id}/${n}.m4a`),
    );
  });

  it("stores the transcriber's recording, so the first recording request makes no second concat", async () => {
    const recording = new Uint8Array([9, 8, 7]);
    const { store, audio, handlers } = setup({
      transcriber: fakeTranscriber({ result: { recording } }),
    });
    const memo = seedWithSegments(store, [0, 1]);
    await handlers.transcribe?.({ memo });

    const combiner = fakeCombiner();
    const media = createMemoMedia({
      store,
      audio,
      combiner,
      speechCache: fakeSpeechCache(),
      assets: fakeAssetStore(),
    });
    const served = await media.recording(memo.id);

    expect(combiner.calls).toEqual([]);
    expect(served.size).toBe(3);
    expect(audio.combined.get(memo.id)).toEqual(recording);
  });

  it("stores no recording when the transcriber returns none, and the combiner builds it on request", async () => {
    const { store, audio, handlers } = setup({ transcriber: fakeTranscriber() });
    const memo = seedWithSegments(store, [0]);
    await handlers.transcribe?.({ memo });
    expect(audio.combined.has(memo.id)).toBe(false);
  });

  it("keeps the transcript when the recording cannot be stored", async () => {
    const { store, audio, handlers } = setup({
      transcriber: fakeTranscriber({ result: { recording: new Uint8Array([1]) } }),
    });
    audio.putCombined = async () => {
      throw new Error("disk full");
    };
    const result = await handlers.transcribe?.({ memo: seedWithSegments(store, [0]) });
    expect(result?.patch).toMatchObject({ transcript: "hello iris" });
  });

  it("omits the cost when the port reports none", async () => {
    const { store, handlers } = setup({ transcriber: fakeTranscriber() });
    const result = await handlers.transcribe?.({ memo: seedWithSegments(store, [0]) });
    expect(result).not.toHaveProperty("costUsd");
  });

  it("throws on an empty transcript", async () => {
    const { store, handlers } = setup({
      transcriber: fakeTranscriber({ result: { text: "  \n" } }),
    });
    await expect(handlers.transcribe?.({ memo: seedWithSegments(store, [0]) })).rejects.toThrow(
      "empty transcript",
    );
  });
});

/** The `cost_*` attributes of the span `fn` runs in, as the step handlers set them. */
async function costAttributesOf(fn: () => Promise<unknown>): Promise<Record<string, unknown>> {
  const { spans } = await recorded(() => withSpan("step", {}, fn));
  const step = spans.find((s) => s.name === "step");
  return Object.fromEntries(
    Object.entries(step?.attributes ?? {}).filter(([key]) => key.startsWith("cost_")),
  );
}

describe("estimated costs", () => {
  it("transcribe stores an estimate's flag in usage and on the span; a reported cost carries none", async () => {
    const estimated = setup({
      transcriber: fakeTranscriber({ result: { costUsd: 0.0007, costEstimated: true } }),
    });
    const memo = seedWithSegments(estimated.store, [0]);
    let result: Awaited<ReturnType<NonNullable<typeof estimated.handlers.transcribe>>> | undefined;
    const attrs = await costAttributesOf(async () => {
      result = await estimated.handlers.transcribe?.({ memo });
    });
    expect(result).toMatchObject({
      usage: { audioSeconds: 12.5, costEstimated: true },
      costUsd: 0.0007,
    });
    expect(attrs).toEqual({ cost_usd: 0.0007, cost_estimated: true });

    const reported = setup();
    const reportedAttrs = await costAttributesOf(async () => {
      result = await reported.handlers.transcribe?.({
        memo: seedWithSegments(reported.store, [0]),
      });
    });
    expect(result).toMatchObject({ usage: { audioSeconds: 12.5 }, costUsd: 0.02 });
    expect(result?.usage).not.toHaveProperty("costEstimated");
    expect(reportedAttrs).toEqual({ cost_usd: 0.02, cost_estimated: false });
  });

  it("summarize's cost is the downstream's own: cost_estimated false", async () => {
    const { store, handlers } = setup();
    const memo = { ...seedMemo(store, "acted"), transcript: "t", replyText: "r" };
    expect(await costAttributesOf(async () => handlers.summarize?.({ memo }))).toEqual({
      cost_usd: 0.001,
      cost_estimated: false,
    });
  });

  it("act merges the flag into the turn's usage and sets it on the span", async () => {
    const { store, handlers } = setup({
      destination: fakeDestination({
        result: { usage: { inputTokens: 10 }, costUsd: 0.002, costEstimated: true },
      }),
    });
    const memo = { ...seedMemo(store, "transcribed"), transcript: "do the thing" };
    let result: Awaited<ReturnType<NonNullable<typeof handlers.act>>> | undefined;
    const attrs = await costAttributesOf(async () => {
      result = await handlers.act?.({ memo });
    });
    expect(result).toMatchObject({
      usage: { inputTokens: 10, costEstimated: true },
      costUsd: 0.002,
    });
    expect(attrs).toEqual({ cost_usd: 0.002, cost_estimated: true });
  });

  it("act without a cost sets no cost attribute at all", async () => {
    const { store, handlers } = setup({ destination: fakeDestination({ result: {} }) });
    const memo = { ...seedMemo(store, "transcribed"), transcript: "do the thing" };
    expect(await costAttributesOf(async () => handlers.act?.({ memo }))).toEqual({});
  });
});

describe("act", () => {
  it("delivers the transcript with the memo's mode and patches the ref, reply, thread, kind, headline and actions", async () => {
    const { store, handlers, destination } = setup();
    const memo = { ...seedMemo(store, "transcribed"), transcript: "do the thing" };
    const result = await handlers.act?.({ memo });
    expect(destination.calls).toEqual([
      { memoId: memo.id, transcript: "do the thing", mode: "auto" },
    ]);
    expect(result).toEqual({
      patch: {
        destinationRef: "session-1",
        replyText: "done",
        thread: { id: "session-1", kind: "hermes", title: "do the thing" },
        kind: "note",
        hermesHeadline: "Hermes headline",
        actions: ["fake_search", "fake_write"],
        activity: FAKE_META.steps,
      },
      usage: { turns: 1 },
      costUsd: 0.1,
    });
  });

  it("passes every mode as the memo has it", async () => {
    const { store, handlers, destination } = setup();
    for (const mode of MEMO_MODES.filter((m) => m !== "transcribe")) {
      const memo = { ...seedMemo(store, "transcribed"), mode, transcript: "t" };
      await handlers.act?.({ memo });
      expect(destination.calls.at(-1)).toEqual({ memoId: memo.id, transcript: "t", mode });
    }
  });

  it("patches null, null and [] when the delivery carries no meta, and never a summary", async () => {
    const destination = metalessDestination();
    const { store, handlers } = setup({ destination });
    const memo = { ...seedMemo(store, "transcribed"), transcript: "plain" };
    const result = await handlers.act?.({ memo });
    expect(result?.patch).toMatchObject({
      replyText: "plain reply",
      kind: null,
      hermesHeadline: null,
      actions: [],
    });
    expect(result?.patch).not.toHaveProperty("summary");
  });

  it("stores kind, headline and actions with the commit, and a re-run replaces them", async () => {
    const withMeta = setup();
    const { store } = withMeta;
    const memo = { ...seedMemo(store, "transcribed"), transcript: "first" };
    const first = await withMeta.handlers.act?.({ memo });
    store.completeStep({
      id: memo.id,
      step: "act",
      from: "transcribed",
      to: "acted",
      patch: first?.patch ?? {},
    });
    expect(store.getMemo(memo.id)).toMatchObject({
      kind: "note",
      hermesHeadline: FAKE_META.headline,
      actions: ["fake_search", "fake_write"],
    });

    // The next run of act has no meta: nothing of the first run's survives.
    const rerun = createStepHandlers({
      store,
      audio: fakeAudio(),
      destination: metalessDestination(),
      notifier: fakeNotifier(),
    });
    transition(store, { id: memo.id, from: "acted", to: "transcribed" });
    const second = await rerun.act?.({ memo: { ...memo, state: "transcribed" } });
    store.completeStep({
      id: memo.id,
      step: "act",
      from: "transcribed",
      to: "acted",
      patch: second?.patch ?? {},
    });
    expect(store.getMemo(memo.id)).toMatchObject({
      kind: null,
      hermesHeadline: null,
      actions: [],
      replyText: "plain reply",
    });
  });

  it("renders the reply's mermaid blocks once it is delivered, and a block that fails never fails the step", async () => {
    const reply = "```mermaid\nA-->B\n```\n```mermaid\nunrenderable\n```";
    const assets = fakeAssetStore();
    const renderer = fakeDiagramRenderer();
    const { store, handlers } = setup({
      destination: fakeDestination({ result: { replyText: reply } }),
      replyAssets: (s) => createReplyAssets({ store: s, assets, renderer }),
    });
    const memo = { ...seedMemo(store, "transcribed"), transcript: "draw it" };
    const result = await handlers.act?.({ memo });

    expect(result?.patch?.replyText).toBe(reply);
    expect(renderer.calls).toEqual(["A-->B", "unrenderable"]);
    // The assets are staged: they reach the wire with the commit of the reply.
    expect(store.getMemo(memo.id)?.replyBlocks).toEqual([]);
    store.completeStep({
      id: memo.id,
      step: "act",
      from: "transcribed",
      to: "acted",
      patch: result?.patch ?? {},
    });
    expect(store.getMemo(memo.id)?.replyBlocks.map((b) => b.index)).toEqual([0]);
    expect(assets.files.size).toBe(4);
  });

  it("persists the thread exactly as the destination reported it", async () => {
    const thread = { id: "other", kind: "hermes" as const, title: "named by the adapter" };
    const { store, handlers } = setup({ destination: fakeDestination({ result: { thread } }) });
    const memo = { ...seedMemo(store, "transcribed"), transcript: "anything" };
    const result = await handlers.act?.({ memo });
    expect(result?.patch?.thread).toEqual(thread);
  });

  it("persists no thread when the destination reports none", async () => {
    const { store, handlers } = setup({ destination: metalessDestination() });
    const memo = { ...seedMemo(store, "transcribed"), transcript: "x" };
    const result = await handlers.act?.({ memo });
    expect(result?.patch).not.toHaveProperty("thread");
  });

  it("omits the cost when the destination reports none", async () => {
    const { store, handlers } = setup({ destination: metalessDestination() });
    const memo = { ...seedMemo(store, "transcribed"), transcript: "x" };
    const result = await handlers.act?.({ memo });
    expect(result).not.toHaveProperty("costUsd");
  });

  it("throws without a transcript", async () => {
    const { store, handlers, destination } = setup();
    await expect(handlers.act?.({ memo: seedMemo(store, "transcribed") })).rejects.toThrow(
      "no transcript",
    );
    expect(destination.calls).toEqual([]);
  });

  it("propagates a delivery failure and writes nothing", async () => {
    const { store, handlers } = setup({
      destination: fakeDestination({ failWith: new Error("hermes down") }),
    });
    const memo = { ...seedMemo(store, "transcribed"), transcript: "t" };
    await expect(handlers.act?.({ memo })).rejects.toThrow("hermes down");
    expect(store.getMemo(memo.id)).toMatchObject({ replyText: null, kind: null, actions: [] });
  });
});

describe("summarize", () => {
  it("summarizes the transcript and the reply with route hermes, nothing else", async () => {
    const { store, handlers, summarizer } = setup();
    const memo = {
      ...seedMemo(store, "acted"),
      transcript: "t",
      replyText: "r",
      actions: ["fake_search"],
    };
    const result = await handlers.summarize?.({ memo });
    expect(summarizer?.calls).toEqual([
      { memoId: memo.id, route: "hermes", transcript: "t", replyText: "r" },
    ]);
    expect(result).toMatchObject({
      patch: { summary: { headline: "Headline", detail: "Detail", spoken: "Spoken." } },
      costUsd: 0.001,
    });
  });

  it("throws without a summarizer, and without a transcript", async () => {
    const none = setup({ summarizer: null });
    const memo = { ...seedMemo(none.store, "acted"), transcript: "t" };
    await expect(none.handlers.summarize?.({ memo })).rejects.toThrow("no summarizer configured");
    const { store, handlers, summarizer } = setup();
    await expect(handlers.summarize?.({ memo: seedMemo(store, "acted") })).rejects.toThrow(
      "no transcript",
    );
    expect(summarizer?.calls).toEqual([]);
  });
});

describe("notify", () => {
  it("notifies with the memo and its summary", async () => {
    const { store, handlers, notifier } = setup();
    const summary = { headline: "h", detail: "d", spoken: "s" };
    const memo = { ...seedMemo(store, "acted"), summary };
    expect(await handlers.notify?.({ memo })).toEqual({});
    expect(notifier.calls).toEqual([{ memo, summary }]);
  });

  it("announces Hermes's headline when triage left no summary", async () => {
    const { store, handlers, notifier } = setup();
    const memo = { ...seedMemo(store, "acted"), transcript: "t", hermesHeadline: "From Hermes" };
    await handlers.notify?.({ memo });
    expect(notifier.calls[0]?.summary).toEqual({ headline: "From Hermes", detail: "", spoken: "" });
  });

  it("prefers triage's headline over Hermes's", async () => {
    const { store, handlers, notifier } = setup();
    const summary = { headline: "From triage", detail: "d", spoken: "s" };
    const memo = { ...seedMemo(store, "acted"), summary, hermesHeadline: "From Hermes" };
    await handlers.notify?.({ memo });
    expect(notifier.calls[0]?.summary).toEqual(summary);
  });

  it("announces a clipped transcript when the memo has no summary and no Hermes headline", async () => {
    const { store, handlers, notifier } = setup();
    const transcript = `  Bitte   erinnere mich ${"morgen ".repeat(20)}an den Termin `;
    const memo = { ...seedMemo(store, "acted"), transcript };
    expect(await handlers.notify?.({ memo })).toEqual({});
    const [call] = notifier.calls;
    expect(call?.memo).toBe(memo);
    expect(call?.summary.headline).toHaveLength(60);
    expect(call?.summary.headline.startsWith("Bitte erinnere mich morgen morgen")).toBe(true);
    expect(call?.summary.headline.endsWith("…")).toBe(true);
    expect(call?.summary.detail.length).toBeLessThanOrEqual(240);
    expect(call?.summary.spoken).toBe("");
  });

  it("clips the headline at 60 code points, not UTF-16 units", async () => {
    const { store, handlers, notifier } = setup();
    const memo = { ...seedMemo(store, "acted"), transcript: "😀".repeat(70) };
    await handlers.notify?.({ memo });
    const headline = notifier.calls[0]?.summary.headline ?? "";
    expect(Array.from(headline)).toHaveLength(60);
    expect(headline).toBe(`${"😀".repeat(59)}…`);
  });

  it("announces a short transcript whole, with no routing prefix cut", async () => {
    const { store, handlers, notifier } = setup();
    const memo = { ...seedMemo(store, "acted"), transcript: "Hermes, kauf Milch" };
    await handlers.notify?.({ memo });
    expect(notifier.calls[0]?.summary.headline).toBe("Hermes, kauf Milch");
  });

  it("throws when there is neither a summary nor a transcript", async () => {
    const { store, handlers } = setup();
    await expect(handlers.notify?.({ memo: seedMemo(store, "acted") })).rejects.toThrow(
      "no transcript",
    );
  });
});

describe("pipeline end to end", () => {
  it("drives a received memo to notified and stores every result", async () => {
    const { store, runner, notifier } = setup();
    const { id } = seedWithSegments(store, [1, 0]);
    await runner.drive(id);
    await runner.idle();

    expect(store.getMemo(id)).toMatchObject({
      state: "notified",
      audioSeconds: 12.5,
      transcript: "hello iris",
      route: null,
      destinationRef: "session-1",
      replyText: "done",
      kind: "note",
      hermesHeadline: "Hermes headline",
      actions: ["fake_search", "fake_write"],
      summary: { headline: "Headline", detail: "Detail", spoken: "Spoken." },
    });
    expect(store.listStepRecords(id).map((s) => [s.step, s.status, s.usage, s.costUsd])).toEqual([
      ["transcribe", "done", { audioSeconds: 12.5 }, 0.02],
      ["act", "done", { turns: 1 }, 0.1],
      ["summarize", "done", null, 0.001],
      ["notify", "done", null, null],
    ]);
    // A short reply with Hermes's own headline notifies at once; triage's summary lands after (step cost included).
    expect(notifier.calls.map((c) => c.summary.headline)).toEqual(["Hermes headline"]);
  });

  it("announces the transcript when Hermes sent no block and triage is not configured", async () => {
    const { store, runner, notifier } = setup({
      destination: metalessDestination(),
      summarizer: null,
    });
    const { id } = seedWithSegments(store, [0]);
    await runner.drive(id);
    expect(store.getMemo(id)).toMatchObject({
      state: "notified",
      kind: null,
      actions: [],
      summary: null,
      replyText: "plain reply",
    });
    expect(notifier.calls.map((c) => c.summary.headline)).toEqual(["hello iris"]);
  });

  it("ends a transcribe-mode memo after transcribe and summarize, announcing the summary headline", async () => {
    const summarizer = fakeSummarizer({ result: { costUsd: 0.001 } });
    const { store, runner, destination, notifier } = setup({ summarizer });
    const id = crypto.randomUUID();
    store.createMemo({
      id,
      mode: "transcribe",
      device: "iphone",
      startedAt: "2026-01-01T00:00:00.000Z",
    });
    store.recordSegment({ id, index: 0, bytes: 1, sha256: "sha-0" });
    store.markReceived({ id, segmentCount: 1 });
    await runner.drive(id);

    expect(store.getMemo(id)).toMatchObject({
      state: "notified",
      transcript: "hello iris",
      route: null,
      replyText: null,
      summary: { headline: "Headline" },
      transcriptGist: null,
      kind: null,
      actions: [],
    });
    expect(store.listStepRecords(id).map((s) => [s.step, s.status])).toEqual([
      ["transcribe", "done"],
      ["summarize", "done"],
      ["notify", "done"],
    ]);
    expect(destination.calls).toEqual([]);
    // Triage sees the transcript alone, with no reply; a transcript this short has no gist.
    expect(summarizer.calls).toEqual([
      expect.objectContaining({ transcript: "hello iris", replyText: null }),
    ]);
    expect(summarizer.calls[0]?.route).not.toBe("hermes");
    expect(summarizer.gistCalls).toEqual([]);
    expect(notifier.calls.map((c) => c.summary.headline)).toEqual(["Headline"]);
  });

  describe("transcript gist", () => {
    const long = "word ".repeat(180).trim(); // 899 characters
    const short = "word ".repeat(40).trim(); // 199 characters
    const run = async (opts: {
      mode: "transcribe" | "auto";
      text: string;
      summarizer?: ReturnType<typeof fakeSummarizer>;
    }) => {
      const summarizer = opts.summarizer ?? fakeSummarizer({ gist: "What was said." });
      const { store, runner, notifier } = setup({
        summarizer,
        transcriber: fakeTranscriber({ result: { text: opts.text } }),
      });
      const id = crypto.randomUUID();
      store.createMemo({
        id,
        mode: opts.mode,
        device: "iphone",
        startedAt: "2026-01-01T00:00:00.000Z",
      });
      store.recordSegment({ id, index: 0, bytes: 1, sha256: "sha-0" });
      store.markReceived({ id, segmentCount: 1 });
      await runner.drive(id);
      await runner.idle();
      return { memo: store.getMemo(id), summarizer, notifier };
    };

    it("is written for a Hermes memo with a long transcript and null for a short one", async () => {
      const withLong = await run({ mode: "auto", text: long });
      expect(withLong.memo).toMatchObject({ state: "notified", transcriptGist: "What was said." });
      expect(withLong.summarizer.gistCalls).toHaveLength(1);
      const withShort = await run({ mode: "auto", text: short });
      expect(withShort.memo).toMatchObject({ state: "notified", transcriptGist: null });
      expect(withShort.summarizer.gistCalls).toEqual([]);
    });

    it("is written for a transcribe memo with a long transcript", async () => {
      const { memo } = await run({ mode: "transcribe", text: long });
      expect(memo).toMatchObject({
        state: "notified",
        transcriptGist: "What was said.",
        summary: { headline: "Headline" },
      });
    });

    it("needs more than 400 characters", async () => {
      expect(
        (await run({ mode: "transcribe", text: "x".repeat(400) })).memo?.transcriptGist,
      ).toBeNull();
      expect((await run({ mode: "transcribe", text: "x".repeat(401) })).memo?.transcriptGist).toBe(
        "What was said.",
      );
    });

    it("a failing gist call keeps the summary and the memo reaches notified", async () => {
      const { memo, notifier } = await run({
        mode: "transcribe",
        text: long,
        summarizer: fakeSummarizer({ gistFailWith: new Error("agw down") }),
      });
      expect(memo).toMatchObject({
        state: "notified",
        failedStep: null,
        transcriptGist: null,
        summary: { headline: "Headline" },
      });
      expect(notifier.calls.map((c) => c.summary.headline)).toEqual(["Headline"]);
    });
  });

  it("waits at transcribed when no destination is configured", async () => {
    const { store, runner, notifier } = setup({ destination: null });
    const { id } = seedWithSegments(store, [0]);
    await runner.drive(id);
    expect(store.getMemo(id)).toMatchObject({ state: "transcribed", failedStep: null });
    expect(notifier.calls).toEqual([]);
  });

  it("announces Hermes's headline when summarize fails for good, and retries it from summarize", async () => {
    const inner = fakeSummarizer();
    let broken = true;
    const summarizer = {
      calls: inner.calls,
      async summarize(params: Parameters<typeof inner.summarize>[0]) {
        if (broken) throw new Error("agw down");
        return inner.summarize(params);
      },
      gist: inner.gist,
      title: inner.title,
    };
    const { store, runner, transcriber, destination, notifier } = setup({ summarizer });
    const { id } = seedWithSegments(store, [0]);
    await runner.drive(id);
    await runner.idle();
    // The memo ends notified without a summary; the alert carries the headline of Hermes's block.
    expect(store.getMemo(id)).toMatchObject({
      state: "notified",
      failedStep: null,
      summary: null,
      hermesHeadline: "Hermes headline",
    });
    expect(store.listStepRecords(id).find((s) => s.step === "summarize")).toMatchObject({
      status: "failed",
      error: "agw down",
    });
    expect(notifier.calls.map((c) => c.summary.headline)).toEqual(["Hermes headline"]);

    broken = false;
    runner.retry({ id, from: "summarize" });
    await runner.idle();

    expect(store.getMemo(id)).toMatchObject({
      state: "notified",
      summary: { headline: "Headline" },
    });
    expect(transcriber.calls).toHaveLength(1);
    expect(destination.calls).toHaveLength(1);
    expect(inner.calls).toHaveLength(1);
    // notify runs again on the retry (a short reply notifies with Hermes's headline before triage returns)
    expect(notifier.calls.map((c) => c.summary.headline)).toEqual([
      "Hermes headline",
      "Hermes headline",
    ]);
  });

  describe("notifying before the summary", () => {
    /** A summarizer whose triage and gist calls wait until the test lets them go. */
    function gatedSummarizer() {
      const inner = fakeSummarizer({ result: { costUsd: 0.001 }, gist: "What was said." });
      const triage = deferred();
      const gist = deferred();
      return {
        inner,
        triage,
        gist,
        summarizer: {
          calls: inner.calls,
          async summarize(params: Parameters<typeof inner.summarize>[0]) {
            await triage.promise;
            return inner.summarize(params);
          },
          async gist(params: Parameters<typeof inner.gist>[0]) {
            await gist.promise;
            return inner.gist(params);
          },
          title: inner.title,
        },
      };
    }
    const long = "word ".repeat(180).trim();

    it("a slow gist does not delay summarize, and still lands in the memo", async () => {
      const { summarizer, gist, triage } = gatedSummarizer();
      triage.resolve();
      const { store, runner, events, notifier } = setup({
        summarizer,
        transcriber: fakeTranscriber({ result: { text: long } }),
      });
      const emitted: { step: string | null; flagChange?: true }[] = [];
      events.subscribe((e) => emitted.push(e));
      const id = crypto.randomUUID();
      store.createMemo({
        id,
        mode: "transcribe",
        device: "iphone",
        startedAt: "2026-01-01T00:00:00.000Z",
      });
      store.recordSegment({ id, index: 0, bytes: 1, sha256: "sha-0" });
      store.markReceived({ id, segmentCount: 1 });

      await runner.drive(id);
      // The gist call is still waiting: the memo is notified, with its headline and no gist.
      expect(store.getMemo(id)).toMatchObject({
        state: "notified",
        summary: { headline: "Headline" },
        transcriptGist: null,
      });
      expect(notifier.calls.map((c) => c.summary.headline)).toEqual(["Headline"]);

      gist.resolve();
      await runner.idle();
      expect(store.getMemo(id)?.transcriptGist).toBe("What was said.");
      // The late patch is announced as a refetch-only update: no alert, no memo.done.
      expect(emitted.at(-1)).toMatchObject({ step: "summarize", flagChange: true });
      expect(notifier.calls).toHaveLength(1);
    });

    it("a Hermes memo with a headline notifies before triage returns and later carries the summary", async () => {
      const { summarizer, triage, inner } = gatedSummarizer();
      const { store, runner, notifier } = setup({ summarizer });
      const { id } = seedWithSegments(store, [0]);

      await runner.drive(id);
      expect(store.getMemo(id)).toMatchObject({
        state: "notified",
        summary: null,
        hermesHeadline: "Hermes headline",
      });
      expect(notifier.calls.map((c) => c.summary.headline)).toEqual(["Hermes headline"]);
      expect(store.listStepRecords(id).find((s) => s.step === "summarize")).toMatchObject({
        status: "done",
        costUsd: null,
      });

      triage.resolve();
      await runner.idle();
      expect(inner.calls).toHaveLength(1);
      expect(store.getMemo(id)).toMatchObject({
        state: "notified",
        summary: { headline: "Headline", detail: "Detail", spoken: "Spoken." },
      });
      expect(store.listStepRecords(id).find((s) => s.step === "summarize")).toMatchObject({
        status: "done",
        costUsd: 0.001,
      });
      expect(notifier.calls).toHaveLength(1);
    });

    it("keeps triage on the path for a reply that is not short", async () => {
      const { summarizer, triage } = gatedSummarizer();
      const destination = fakeDestination({
        result: { replyText: "A sentence of the reply. ".repeat(40) },
      });
      const { store, runner, notifier } = setup({ summarizer, destination });
      const { id } = seedWithSegments(store, [0]);
      const driven = runner.drive(id);
      await Bun.sleep(20);
      // Speech reads the triage line of a long reply the moment the memo is done, so notify waits for it.
      expect(notifier.calls).toEqual([]);
      triage.resolve();
      await driven;
      expect(notifier.calls.map((c) => c.summary.headline)).toEqual(["Headline"]);
      expect(store.getMemo(id)?.summary).toMatchObject({ spoken: "Spoken." });
    });

    it("keeps triage on the path when Hermes sent no headline", async () => {
      const { summarizer, triage } = gatedSummarizer();
      const { store, runner, notifier } = setup({ summarizer, destination: metalessDestination() });
      const { id } = seedWithSegments(store, [0]);
      const driven = runner.drive(id);
      await Bun.sleep(20);
      expect(notifier.calls).toEqual([]);
      triage.resolve();
      await driven;
      expect(notifier.calls.map((c) => c.summary.headline)).toEqual(["Headline"]);
    });
  });

  it("skips summarize when no summarizer is configured: the memo ends notified", async () => {
    const { store, runner, notifier } = setup({ summarizer: null });
    const { id } = seedWithSegments(store, [0]);
    await runner.drive(id);
    expect(store.getMemo(id)).toMatchObject({ state: "notified", summary: null });
    expect(store.listStepRecords(id).find((s) => s.step === "summarize")).toMatchObject({
      status: "failed",
      error: expect.stringContaining("no summarizer configured"),
    });
    expect(notifier.calls).toHaveLength(1);
  });

  it("fails at act on a delivery failure and recovers with a retry from act, without re-transcribing", async () => {
    const inner = fakeDestination();
    let broken = true;
    const destination: FakeDestination = {
      calls: inner.calls,
      stop: async () => "not_running",
      async deliver(params) {
        if (broken) throw new Error("hermes down");
        return inner.deliver(params);
      },
    };
    const { store, runner, transcriber, notifier } = setup({ destination });
    const { id } = seedWithSegments(store, [0]);
    await runner.drive(id);
    expect(store.getMemo(id)).toMatchObject({
      state: "failed",
      failedStep: "act",
      error: "hermes down",
    });

    broken = false;
    runner.retry({ id, from: "act" });
    await runner.idle();

    expect(store.getMemo(id)).toMatchObject({ state: "notified", kind: "note" });
    expect(transcriber.calls).toHaveLength(1);
    expect(notifier.calls).toHaveLength(1);
  });

  it("retries a failed notify without delivering again", async () => {
    let broken = true;
    const inner = fakeNotifier();
    const notifier: ReturnType<typeof fakeNotifier> = {
      ...inner,
      async notify(params) {
        if (broken) throw new Error("apns down");
        return inner.notify(params);
      },
    };
    const { store, runner, destination } = setup({ notifier });
    const { id } = seedWithSegments(store, [0]);
    await runner.drive(id);
    expect(store.getMemo(id)).toMatchObject({ state: "failed", failedStep: "notify" });

    broken = false;
    runner.retry({ id, from: "notify" });
    await runner.idle();

    expect(store.getMemo(id)?.state).toBe("notified");
    expect(destination.calls).toHaveLength(1);
    expect(inner.calls.map((c) => c.summary.headline)).toEqual(["Headline"]);
  });
});

/** A Hermes whose turns finish only when the test says so, recording how many ran at once. */
function gatedHermes() {
  const state = { running: 0, peak: 0, started: [] as string[] };
  const gates: Array<() => void> = [];
  const calls: FakeDestination["calls"] = [];
  const destination: FakeDestination = {
    calls,
    stop: async () => "not_running",
    async deliver(params) {
      calls.push(params);
      const { memoId, threadId } = params;
      state.started.push(memoId);
      state.running++;
      state.peak = Math.max(state.peak, state.running);
      await new Promise<void>((release) => gates.push(release));
      state.running--;
      return { ref: threadId ?? memoId, replyText: "ok" };
    },
  };
  return { state, gates, destination };
}

const tick = () => new Promise((resolve) => setTimeout(resolve, 5));

function twoTurns(threads: [string, string]) {
  const hermes = gatedHermes();
  const ctx = setup({ destination: hermes.destination });
  const memos = threads.map((threadId, i) => {
    ctx.db
      .query(
        "INSERT OR IGNORE INTO threads (id, kind, title, created_at, updated_at) VALUES (?, 'hermes', 'earlier', 'c', 'u')",
      )
      .run(threadId);
    const { memo } = ctx.store.createTextMemo({
      id: crypto.randomUUID(),
      mode: "auto",
      device: "iphone",
      startedAt: "2026-01-01T00:00:00.000Z",
      text: `turn ${i}`,
      threadId,
    });
    return memo;
  });
  return { ...hermes, handlers: ctx.handlers, memos };
}

describe("a memo that continues a thread", () => {
  const THREAD = "0b1f6c52-4a7d-4e90-8c13-9d2a5e7f1b34";

  /** A text memo created in `THREAD`, with the thread row the earlier turn left behind. */
  function continuing(mode: "chat" | "auto" = "auto") {
    const ctx = setup();
    ctx.db
      .query(
        "INSERT INTO threads (id, kind, title, created_at, updated_at) VALUES (?, 'hermes', 'earlier', 'c', 'u')",
      )
      .run(THREAD);
    const { memo } = ctx.store.createTextMemo({
      id: crypto.randomUUID(),
      mode,
      device: "iphone",
      startedAt: "2026-01-01T00:00:00.000Z",
      text: "and then?",
      threadId: THREAD,
    });
    return { ...ctx, memo };
  }

  it("delivers into the thread's session with the memo's mode", async () => {
    const { handlers, destination, memo } = continuing("chat");
    const result = await handlers.act?.({ memo });
    expect(destination.calls).toEqual([
      { memoId: memo.id, transcript: "and then?", mode: "chat", threadId: THREAD },
    ]);
    expect(result?.patch).toMatchObject({
      destinationRef: THREAD,
      thread: { id: THREAD, kind: "hermes" },
      kind: "note",
    });
  });

  it("sends no thread for a memo whose thread is its own session", async () => {
    const { store, handlers, destination } = setup();
    const memo = { ...seedMemo(store, "transcribed"), transcript: "again" };
    await handlers.act?.({ memo: { ...memo, threadId: memo.id } });
    expect(destination.calls).toEqual([{ memoId: memo.id, transcript: "again", mode: "auto" }]);
  });

  describe("turns into one session", () => {
    it("makes the second memo of a thread wait for the first, without failing it", async () => {
      const { handlers, memos, state, gates } = twoTurns([THREAD, THREAD]);
      const ids = memos.map((memo) => memo.id);
      const [first, second] = memos.map((memo) => handlers.act?.({ memo })) as [
        Promise<unknown>,
        Promise<unknown>,
      ];
      await tick();
      expect(state.started).toEqual(ids.slice(0, 1));

      gates[0]?.();
      await first;
      await tick();
      expect(state.started).toEqual(ids);

      gates[1]?.();
      await expect(second).resolves.toMatchObject({ patch: { destinationRef: THREAD } });
      expect(state.peak).toBe(1);
    });

    it("hands only the wait behind another turn to the runner's whileWaiting", async () => {
      const { handlers, memos, gates } = twoTurns([THREAD, THREAD]);
      let waits = 0;
      const whileWaiting = <T>(wait: Promise<T>) => {
        waits++;
        return wait;
      };
      const [first, second] = memos.map((memo) => handlers.act?.({ memo, whileWaiting })) as [
        Promise<unknown>,
        Promise<unknown>,
      ];
      await tick();
      expect(waits).toBe(1);
      gates[0]?.();
      await first;
      await tick();
      gates[1]?.();
      await second;
    });

    it("queues the memo that opened a session behind a continuation delivering into it", async () => {
      const hermes = gatedHermes();
      const ctx = setup({ destination: hermes.destination });
      const opener = seedMemo(ctx.store, "transcribed");
      const openerMemo = { ...opener, transcript: "first", threadId: null };
      ctx.db
        .query(
          "INSERT INTO threads (id, kind, title, created_at, updated_at) VALUES (?, 'hermes', 'earlier', 'c', 'u')",
        )
        .run(opener.id);
      const { memo: continued } = ctx.store.createTextMemo({
        id: crypto.randomUUID(),
        mode: "auto",
        device: "iphone",
        startedAt: "2026-01-01T00:00:00.000Z",
        text: "next",
        threadId: opener.id,
      });
      const running = [continued, openerMemo].map((memo) => ctx.handlers.act?.({ memo }));
      await tick();
      expect(hermes.state.started).toEqual([continued.id]);
      hermes.gates[0]?.();
      await tick();
      expect(hermes.state.started).toEqual([continued.id, opener.id]);
      hermes.gates[1]?.();
      await Promise.all(running);
      expect(hermes.state.peak).toBe(1);
    });

    it("says on the act span how long a turn waited for the one ahead", async () => {
      const { handlers, memos, gates } = twoTurns([THREAD, THREAD]);
      const { spans } = await recorded(async () => {
        const running = memos.map((memo) =>
          withSpan("act", { memo_id: memo.id }, async () => handlers.act?.({ memo })),
        );
        await new Promise((resolve) => setTimeout(resolve, 40));
        gates[0]?.();
        await tick();
        gates[1]?.();
        await Promise.all(running);
      });
      const queued = memos.map(
        (memo) =>
          spans.find((s) => s.name === "act" && s.attributes["memo_id"] === memo.id)?.attributes[
            "queued_ms"
          ] as number,
      );
      expect(queued[0]).toBeLessThan(30);
      expect(queued[1]).toBeGreaterThanOrEqual(30);
    });

    it("does not make different threads wait for each other", async () => {
      const { handlers, memos, state, gates } = twoTurns([THREAD, "other-thread"]);
      const running = memos.map((memo) => handlers.act?.({ memo }));
      await tick();
      expect(state.peak).toBe(2);
      for (const gate of gates) gate();
      await Promise.all(running);
    });
  });
});

describe("act with model presets", () => {
  const THREAD = "0b1f6c52-4a7d-4e90-8c13-9d2a5e7f1b34";
  const LARGE = { provider: "gateway", model: "large-model" };
  const SMALL = { provider: "gateway", model: "small-model" };

  /** A text memo on `preset`, continuing a thread whose latest turn ran on `threadPreset` (no thread row when undefined). */
  function memoOn(
    ctx: ReturnType<typeof setup>,
    params: { preset: string | null; threadPreset?: string | null },
  ) {
    if (params.threadPreset !== undefined) {
      ctx.db
        .query(
          "INSERT INTO threads (id, kind, title, preset, created_at, updated_at) VALUES (?, 'hermes', 'earlier', ?, 'c', 'u')",
        )
        .run(THREAD, params.threadPreset);
    }
    return ctx.store.createTextMemo({
      id: crypto.randomUUID(),
      mode: "auto",
      device: "iphone",
      startedAt: "2026-01-01T00:00:00.000Z",
      text: "and then?",
      ...(params.threadPreset !== undefined && { threadId: THREAD }),
      preset: params.preset,
    }).memo;
  }

  it("asks Hermes for the preset's provider, model and effort when it opens a conversation", async () => {
    const ctx = setup({ presets: testPresets() });
    const memo = memoOn(ctx, { preset: "smart" });
    await ctx.handlers.act?.({ memo });
    expect(ctx.destination.calls).toEqual([
      {
        memoId: memo.id,
        transcript: "and then?",
        mode: "auto",
        model: { ...LARGE, effort: "medium" },
      },
    ]);
  });

  it("runs a memo with no preset on the default", async () => {
    const ctx = setup({ presets: testPresets() });
    const memo = memoOn(ctx, { preset: null });
    await ctx.handlers.act?.({ memo });
    expect(ctx.destination.calls[0]?.model).toEqual({ ...SMALL, effort: "high" });
  });

  it("asks for no model, as before, when no presets are configured", async () => {
    const ctx = setup();
    const memo = memoOn(ctx, { preset: "smart" });
    await ctx.handlers.act?.({ memo });
    expect(ctx.destination.calls[0]).not.toHaveProperty("model");
    expect(ctx.destination.calls[0]).not.toHaveProperty("switchModel");
  });

  it("keeps the thread on its model when the preset is the one it runs on", async () => {
    const ctx = setup({ presets: testPresets() });
    const memo = memoOn(ctx, { preset: "smart", threadPreset: "smart" });
    await ctx.handlers.act?.({ memo });
    expect(ctx.destination.calls[0]).toMatchObject({
      threadId: THREAD,
      model: { effort: "medium" },
    });
    expect(ctx.destination.calls[0]).not.toHaveProperty("switchModel");
  });

  it("switches the thread's model when another preset is asked for", async () => {
    const ctx = setup({ presets: testPresets() });
    const memo = memoOn(ctx, { preset: "smart", threadPreset: "standard" });
    await ctx.handlers.act?.({ memo });
    expect(ctx.destination.calls[0]).toMatchObject({
      threadId: THREAD,
      model: { ...LARGE, effort: "medium" },
      switchModel: true,
    });
  });

  it("treats a thread from before presets as running on the default", async () => {
    const ctx = setup({ presets: testPresets() });
    const onDefault = memoOn(ctx, { preset: "standard", threadPreset: null });
    await ctx.handlers.act?.({ memo: onDefault });
    expect(ctx.destination.calls[0]).not.toHaveProperty("switchModel");

    const other = setup({ presets: testPresets() });
    const smart = memoOn(other, { preset: "smart", threadPreset: null });
    await other.handlers.act?.({ memo: smart });
    expect(other.destination.calls[0]).toMatchObject({ switchModel: true });
  });

  it("locks the model again when the thread's stored preset left the configuration", async () => {
    const ctx = setup({ presets: testPresets() });
    const memo = memoOn(ctx, { preset: "standard", threadPreset: "retired" });
    await ctx.handlers.act?.({ memo });
    expect(ctx.destination.calls[0]).toMatchObject({ switchModel: true });
  });

  it("switches the model for a follow-up that runs before the opening turn's reply is committed", async () => {
    const ctx = setup({ presets: testPresets() });
    const opener = {
      ...seedMemo(ctx.store, "transcribed"),
      transcript: "first",
      preset: "standard",
    };
    await ctx.handlers.act?.({ memo: opener });
    const { memo: next } = ctx.store.createMemo({
      id: crypto.randomUUID(),
      mode: "auto",
      device: "iphone",
      startedAt: "2026-01-01T00:00:01.000Z",
      threadId: opener.id,
      preset: "smart",
    });
    await ctx.handlers.act?.({ memo: { ...next, transcript: "second" } });
    expect(ctx.destination.calls[1]).toMatchObject({ threadId: opener.id, switchModel: true });
    expect(ctx.destination.calls[1]).not.toHaveProperty("openSession");
  });

  it("switches the model when the entry the thread runs on was edited under its id", async () => {
    const ctx = setup({ presets: testPresets() });
    const memo = memoOn(ctx, { preset: "smart", threadPreset: "smart" });
    ctx.db
      .query("UPDATE threads SET preset_run = ? WHERE id = ?")
      .run(JSON.stringify({ ...SMALL, effort: "low" }), THREAD);
    await ctx.handlers.act?.({ memo });
    expect(ctx.destination.calls[0]).toMatchObject({ switchModel: true });
  });

  it("records the preset it ran on as the thread's current one", async () => {
    const ctx = setup({ presets: testPresets() });
    const memo = memoOn(ctx, { preset: "thorough", threadPreset: "standard" });
    const result = await ctx.handlers.act?.({ memo });
    expect(result?.patch).toMatchObject({ thread: { id: THREAD, preset: "thorough" } });
  });

  it("runs a memo whose preset left the configuration on the default", async () => {
    const ctx = setup({ presets: testPresets() });
    const memo = memoOn(ctx, { preset: "retired" });
    const result = await ctx.handlers.act?.({ memo });
    expect(ctx.destination.calls[0]?.model).toEqual({ ...SMALL, effort: "high" });
    expect(result?.patch).toMatchObject({ thread: { preset: "standard" } });
  });

  it("leaves the thread's preset alone when no presets are configured", async () => {
    const ctx = setup();
    const memo = memoOn(ctx, { preset: null });
    const result = await ctx.handlers.act?.({ memo });
    expect((result?.patch as { thread?: object } | undefined)?.thread).not.toHaveProperty("preset");
  });
});
