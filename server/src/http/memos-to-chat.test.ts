import { describe, expect, it } from "bun:test";
import type { Presets } from "../memo/presets.js";
import { fakeAudio, testPresets } from "../memo/test-support.js";
import { createStepHandlers } from "../pipeline/steps.js";
import { CHATS_HEADING } from "../post/post.js";
import { drawImage } from "../media/test-support.js";
import {
  fakeDestination,
  fakeFactoryChat,
  fakeImageNormalizer,
  fakeNotifier,
  fakeTranscriber,
} from "../ports/fakes.js";
import { TransientError } from "../ports/transient.js";
import { call, PHONE, testApp } from "./test-support.js";

const START = "2026-01-01T00:00:00.000Z";

function setup(options: { failures?: Error[]; chats?: boolean; presets?: Presets } = {}) {
  const hermes = fakeDestination({ sessionPerMemo: true });
  const factory = fakeFactoryChat({ failures: options.failures ?? [] });
  const notifier = fakeNotifier();
  const waits: number[] = [];
  const ctx = testApp({
    chats: options.chats ?? true,
    imageNormalizer: fakeImageNormalizer(),
    ...(options.presets && { presets: options.presets }),
    sleep: async (ms) => void waits.push(ms),
    handlers: (store) =>
      createStepHandlers({
        store,
        audio: fakeAudio(),
        transcriber: fakeTranscriber(),
        destination: hermes,
        factoryChat: factory,
        notifier,
        ...(options.presets && { presets: options.presets }),
      }),
  });
  return { ...ctx, hermes, factory, notifier, waits };
}

type Setup = ReturnType<typeof setup>;

const post = (ctx: Setup, path: string, json: Record<string, unknown>) =>
  call(ctx.app, { method: "POST", path, headers: PHONE, json });

async function typed(ctx: Setup, extra: Record<string, unknown> = {}) {
  const id = crypto.randomUUID();
  const res = await post(ctx, "/v1/memos/text", {
    id,
    mode: "hermes",
    startedAt: START,
    text: "Keep the old name.",
    ...extra,
  });
  await ctx.runner.idle();
  ctx.clock.advance(1000);
  return { id, res };
}

async function recorded(ctx: Setup, params: { create?: object; complete?: object } = {}) {
  const id = crypto.randomUUID();
  const created = await post(ctx, "/v1/memos", {
    id,
    mode: "transcribe",
    startedAt: START,
    ...params.create,
  });
  expect(created.status).toBe(201);
  const segment = await call(ctx.app, {
    method: "PUT",
    path: `/v1/memos/${id}/segments/0`,
    headers: { ...PHONE, "content-type": "audio/mp4" },
    body: new Uint8Array([1, 2, 3]),
  });
  expect(segment.status).toBe(200);
  const res = await post(ctx, `/v1/memos/${id}/complete`, { segmentCount: 1, ...params.complete });
  await ctx.runner.idle();
  ctx.clock.advance(1000);
  return { id, res };
}

interface Stored {
  state: string;
  failedStep: string | null;
  error: string | null;
  replyText: string | null;
  threadId?: string;
  to?: unknown;
  chat?: unknown;
}

const memo = async (ctx: Setup, id: string) =>
  (await (await call(ctx.app, { path: `/v1/memos/${id}`, headers: PHONE })).json()) as Stored;

const transient = () => new TransientError("factory 503", "after_send");

describe("a memo with a factory chat as its receiver", () => {
  it("is delivered once as memo id and receiver, whatever its mode, and Hermes hears nothing", async () => {
    const ctx = setup();
    const { id } = await recorded(ctx, { create: { to: { chat: 7 } } });

    expect(ctx.factory.said).toEqual([{ memoId: id, to: { chat: 7 } }]);
    expect(ctx.hermes.calls).toEqual([]);
    const stored = await memo(ctx, id);
    expect(stored).toMatchObject({
      state: "notified",
      replyText: null,
      threadId: id,
      to: { chat: 7 },
      chat: { number: 7, message: 1, title: "Chat 7", url: "https://console.example/chats/7" },
    });
    // The notifier is told so the Live Activity ends; a memo with a receiver rings nothing there (notifier-apns.test.ts).
    expect(ctx.notifier.calls.map((c) => c.memo.to)).toEqual([{ chat: 7 }]);
  });

  it("opens a new chat of a product", async () => {
    const ctx = setup();
    const { id } = await typed(ctx, { to: { product: "iris" } });

    expect(ctx.factory.said).toEqual([{ memoId: id, to: { product: "iris" } }]);
    expect(await memo(ctx, id)).toMatchObject({ state: "notified", to: { product: "iris" } });
  });

  it("takes the last receiver named until complete", async () => {
    const chat = setup();
    const { id } = await recorded(chat, {
      create: { to: { chat: 7 } },
      complete: { to: { chat: 8 } },
    });
    expect(chat.factory.said).toEqual([{ memoId: id, to: { chat: 8 } }]);

    const back = setup();
    const again = await recorded(back, {
      create: { mode: "hermes", to: { chat: 7 } },
      complete: { to: "hermes" },
    });
    expect(back.factory.said).toEqual([]);
    expect(back.hermes.calls).toHaveLength(1);
    expect(await memo(back, again.id)).not.toHaveProperty("to");
  });

  it("keeps the conversation's preset when a memo goes back from a chat to Hermes", async () => {
    const ctx = setup({ presets: testPresets() });
    const first = await typed(ctx, { preset: "smart" });
    await recorded(ctx, {
      create: { mode: "hermes", threadId: first.id, to: { chat: 7 } },
      complete: { to: "hermes" },
    });

    expect(ctx.hermes.calls.at(-1)).toMatchObject({ model: ctx.hermes.calls[0]?.model });
    expect(ctx.hermes.calls.at(-1)).not.toHaveProperty("switchModel");
  });

  it("goes to Hermes without a receiver", async () => {
    const ctx = setup();
    const { id } = await typed(ctx);

    expect(ctx.hermes.calls.map((c) => c.memoId)).toEqual([id]);
    expect(ctx.factory.said).toEqual([]);
    expect(await memo(ctx, id)).not.toHaveProperty("to");
  });

  it("names the same memo again every 30 s while the factory does not answer", async () => {
    const ctx = setup({ failures: [transient(), transient()] });
    const { id } = await typed(ctx, { to: { chat: 7 } });

    expect(ctx.factory.said.map((s) => s.memoId)).toEqual([id, id, id]);
    expect(ctx.waits).toEqual([30_000, 30_000]);
    expect(await memo(ctx, id)).toMatchObject({ state: "notified", chat: { message: 1 } });
  });

  it("fails at act after 15 minutes of no answer", async () => {
    const ctx = setup({ failures: Array.from({ length: 31 }, transient) });
    const { id } = await typed(ctx, { to: { chat: 7 } });

    expect(ctx.factory.said).toHaveLength(31);
    expect(await memo(ctx, id)).toMatchObject({ state: "failed", failedStep: "act" });
  });

  it("fails at once with the factory's words when it refuses", async () => {
    const refusal = new Error("factory 422: the memo is older than a day");
    const ctx = setup({ failures: [refusal] });
    const { id } = await typed(ctx, { to: { chat: 7 } });

    expect(ctx.factory.said).toHaveLength(1);
    expect(ctx.waits).toEqual([]);
    const stored = await memo(ctx, id);
    expect(stored).toMatchObject({ state: "failed", failedStep: "act", threadId: id });
    expect(stored.error).toContain("older than a day");
  });

  it("tells the next Hermes turn of the conversation what he said to the chat", async () => {
    const ctx = setup();
    const first = await typed(ctx, { to: { chat: 7 } });
    await typed(ctx, { text: "What did I just say?", threadId: first.id });

    const [turn] = ctx.hermes.calls;
    expect(turn?.threadId).toBe(first.id);
    expect(turn?.preface).toStartWith(CHATS_HEADING);
    expect(turn?.preface).toContain('chat #7 "Chat 7", message 1');
    expect(turn?.preface).toContain("Keep the old name.");

    await typed(ctx, { text: "Thanks.", threadId: first.id });
    expect(ctx.hermes.calls.at(-1)?.preface).toBeUndefined();
  });

  it("tells Hermes of a delivery that landed only after a later turn was answered", async () => {
    const ctx = setup({ failures: [new Error("factory 409: the chat is closed")] });
    const first = await typed(ctx, { to: { chat: 7 } });
    await typed(ctx, { text: "And another thing.", threadId: first.id });
    expect(ctx.hermes.calls.at(-1)?.preface).toBeUndefined();

    await post(ctx, `/v1/memos/${first.id}/retry`, { from: "act" });
    await ctx.runner.idle();
    ctx.clock.advance(1000);
    await typed(ctx, { text: "Thanks.", threadId: first.id });
    expect(ctx.hermes.calls.at(-1)?.preface).toContain("Keep the old name.");

    await typed(ctx, { text: "Again.", threadId: first.id });
    expect(ctx.hermes.calls.at(-1)?.preface).toBeUndefined();
  });

  it("names a chat message again only when the turn that carried it failed", async () => {
    const ctx = setup();
    const first = await typed(ctx, { to: { chat: 7 } });
    const deliver = ctx.hermes.deliver;
    ctx.hermes.deliver = async () => {
      ctx.hermes.deliver = deliver;
      throw new Error("hermes down");
    };
    await typed(ctx, { text: "One.", threadId: first.id });
    await typed(ctx, { text: "Two.", threadId: first.id });
    expect(ctx.hermes.calls.at(-1)?.preface).toContain("Keep the old name.");
  });

  it("keeps a conversation in the chats list when its newest memo is a transcribe one for a chat", async () => {
    const ctx = setup();
    const first = await typed(ctx);
    const followUp = await recorded(ctx, { create: { threadId: first.id, to: { chat: 7 } } });
    const ids = async (transcripts: string) => {
      const res = await call(ctx.app, {
        path: `/v1/memos?collapse=thread&transcripts=${transcripts}`,
        headers: PHONE,
      });
      return ((await res.json()) as { items: { id: string }[] }).items.map((item) => item.id);
    };

    expect(await ids("exclude")).toEqual([followUp.id]);
    expect(await ids("only")).toEqual([]);
  });

  it("takes no pictures", async () => {
    const ctx = setup();
    const uploaded = await call(ctx.app, {
      method: "POST",
      path: "/v1/uploads",
      headers: { ...PHONE, "content-type": "image/png" },
      body: drawImage({ format: "png", width: 40, height: 30 }),
    });
    expect(uploaded.status).toBe(200);
    const { ref } = (await uploaded.json()) as { ref: string };
    const { res } = await typed(ctx, { to: { chat: 7 }, images: [ref] });

    expect(res.status).toBe(400);
    expect(await res.json()).toMatchObject({
      message: "a memo for a factory chat takes no images",
    });
    expect(ctx.factory.said).toEqual([]);
  });

  it("is 503 and unlisted without the factory's chats", async () => {
    const ctx = setup({ chats: false });
    const { res } = await typed(ctx, { to: { chat: 7 } });
    expect(res.status).toBe(503);

    const capabilities = async (of: Setup) =>
      (await (await call(of.app, { path: "/v1/capabilities", headers: PHONE })).json()) as object;
    expect(await capabilities(ctx)).not.toHaveProperty("chats");
    expect(await capabilities(setup())).toHaveProperty("chats", true);
  });
});
