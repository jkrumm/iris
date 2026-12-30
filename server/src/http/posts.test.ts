import { describe, expect, it } from "bun:test";
import { fakeAudio } from "../memo/test-support.js";
import { createStepHandlers } from "../pipeline/steps.js";
import { MAX_POSTS_PER_WINDOW, POSTS_HEADING } from "../post/post.js";
import { fakeAssetStore, fakeDestination, fakeNotifier } from "../ports/fakes.js";
import { call, MAC, PHONE, testApp } from "./test-support.js";

const START = "2026-01-01T00:00:00.000Z";
const TABLE = "| project | cost |\n| --- | --- |\n| one | 3 |\n| two | 4 |";
const SHOW = ["```iris-show", '{"type":"stat","items":[{"label":"Open","value":"3"}]}', "```"].join(
  "\n",
);

function setup() {
  const hermes = fakeDestination({ sessionPerMemo: true });
  const assets = fakeAssetStore();
  const ctx = testApp({
    assets,
    handlers: (store) =>
      createStepHandlers({
        store,
        audio: fakeAudio(),
        destination: hermes,
        notifier: fakeNotifier(),
      }),
  });
  return { ...ctx, hermes };
}

type Setup = ReturnType<typeof setup>;

interface Posted {
  id: string;
  conversationId: string;
  createdAt: string;
}

const send = (ctx: Setup, json: Record<string, unknown> = {}, headers = MAC) =>
  call(ctx.app, {
    method: "POST",
    path: "/v1/posts",
    headers,
    json: { from: "Reports", body: "The week is in.\n\nMore below.", ...json },
  });

async function post(ctx: Setup, json: Record<string, unknown> = {}, headers = MAC) {
  const res = await send(ctx, json, headers);
  expect(res.status).toBe(201);
  ctx.clock.advance(1000);
  return (await res.json()) as Posted;
}

async function answer(ctx: Setup, threadId: string, text: string) {
  const res = await call(ctx.app, {
    method: "POST",
    path: "/v1/memos/text",
    json: { id: crypto.randomUUID(), mode: "hermes", startedAt: START, text, threadId },
  });
  expect(res.status).toBe(202);
  await ctx.runner.idle();
  ctx.clock.advance(1000);
}

interface Detail {
  thread: { title: string; unread: number; kind: string };
  memos: { id: string; from?: string; state: string; replyArtifacts?: { assetId: string }[] }[];
  messages: { role: string; from?: string; content: string; memoId: string }[];
}

const detail = async (ctx: Setup, id: string, headers = PHONE) =>
  (await (await call(ctx.app, { path: `/v1/threads/${id}`, headers })).json()) as Detail;

const read = (ctx: Setup, id: string, headers = PHONE) =>
  call(ctx.app, { method: "POST", path: `/v1/threads/${id}/read`, headers });

describe("POST /v1/posts", () => {
  it("opens a conversation titled by the title, else the first line, holding one agent message", async () => {
    const ctx = setup();
    const titled = await post(ctx, { title: "Usage, week 50" });
    const untitled = await post(ctx);

    expect(titled.conversationId).toBe(titled.id);
    const first = await detail(ctx, titled.conversationId);
    expect(first.thread).toMatchObject({ title: "Usage, week 50", kind: "hermes", unread: 1 });
    expect(first.messages).toEqual([
      expect.objectContaining({
        role: "agent",
        from: "Reports",
        memoId: titled.id,
        content: "The week is in.\n\nMore below.",
      }),
    ]);
    expect(first.memos).toEqual([expect.objectContaining({ from: "Reports", state: "notified" })]);
    expect((await detail(ctx, untitled.conversationId)).thread.title).toBe("The week is in.");
  });

  it("appends to the standing conversation of the sender and key", async () => {
    const ctx = setup();
    const one = await post(ctx, { conversation: "usage", title: "Usage" });
    const two = await post(ctx, { conversation: "usage", title: "Later", body: "Second." });
    const other = await post(ctx, { conversation: "usage" }, PHONE);

    expect(two.conversationId).toBe(one.conversationId);
    expect(other.conversationId).not.toBe(one.conversationId);
    const thread = await detail(ctx, one.conversationId);
    expect(thread.thread).toMatchObject({ title: "Usage", unread: 2 });
    expect(thread.messages.map((m) => m.memoId)).toEqual([one.id, two.id]);
  });

  it("is idempotent by key and refuses another body under it", async () => {
    const ctx = setup();
    const first = await post(ctx, { key: "week-50" });
    const again = await send(ctx, { key: "week-50" });
    expect(again.status).toBe(200);
    expect(await again.json()).toEqual(first);
    expect((await send(ctx, { key: "week-50", body: "Other." })).status).toBe(409);
    expect(ctx.notifier.postCalls).toHaveLength(1);
    // Another token's key is its own.
    expect((await send(ctx, { key: "week-50" }, PHONE)).status).toBe(201);
  });

  it("alerts once per post with the title and first sentence, and a quiet post not at all", async () => {
    const ctx = setup();
    const loud = await post(ctx, { title: "Usage", conversation: "usage" });
    await post(ctx, { conversation: "usage", notify: "quiet" });
    await post(ctx, { body: `${TABLE}\n` });

    expect(ctx.notifier.postCalls).toEqual([
      {
        postId: loud.id,
        threadId: loud.conversationId,
        title: "Usage",
        body: "The week is in.",
      },
      expect.objectContaining({ title: "Reports" }),
    ]);
  });

  it("keeps a quiet post out of memo.updated, which the Mac banners from, and marks it", async () => {
    const ctx = setup();
    const seen: string[] = [];
    ctx.events.subscribe((event) => seen.push(event.id));
    const quiet = await post(ctx, { notify: "quiet", conversation: "usage" });
    const loud = await post(ctx, { conversation: "usage" });
    expect(seen).toEqual([loud.id]);
    const { memos } = await detail(ctx, quiet.conversationId);
    expect(memos).toEqual([
      expect.objectContaining({ id: quiet.id, quiet: true }),
      expect.not.objectContaining({ quiet: true }),
    ]);
  });

  it("stores the body's fences as artifacts and asks nothing from an iris-ask fence", async () => {
    const ctx = setup();
    const ask =
      '```iris-ask\n{"question":"Go?","options":[{"id":"a","label":"A"},{"id":"b","label":"B"}]}\n```';
    const sent = await post(ctx, { body: `Numbers.\n\n${SHOW}\n\n${ask}` });
    const { memos } = await detail(ctx, sent.conversationId);
    const assetId = memos[0]?.replyArtifacts?.[0]?.assetId;
    expect(assetId).toBeString();
    const file = await call(ctx.app, { path: `/v1/memos/${sent.id}/assets/${assetId}` });
    expect(await file.json()).toMatchObject({ type: "stat" });
    expect(ctx.asks.list({})).toEqual([]);
  });

  it("lists a posted conversation with its unread count in the collapsed list", async () => {
    const ctx = setup();
    const sent = await post(ctx, { title: "Usage" });
    const list = await call(ctx.app, { path: "/v1/memos?collapse=thread&thread=true" });
    expect(((await list.json()) as { items: unknown[] }).items).toEqual([
      expect.objectContaining({
        id: sent.id,
        from: "Reports",
        conversation: { id: sent.id, title: "Usage", turns: 1, unread: 1 },
      }),
    ]);
  });

  it("limits the body and the posts of an hour per token, and refuses what it cannot read", async () => {
    const ctx = setup();
    const big = await send(ctx, { body: "x".repeat(64 * 1024 + 1) });
    expect(big.status).toBe(413);
    expect(await big.json()).toMatchObject({ error: "too_large", maxBytes: 64 * 1024 });
    expect((await send(ctx, { body: "x".repeat(64 * 1024), notify: "quiet" })).status).toBe(201);
    for (let i = 1; i < MAX_POSTS_PER_WINDOW; i++) await post(ctx, { notify: "quiet" });
    const over = await send(ctx);
    expect(over.status).toBe(429);
    expect(await over.json()).toMatchObject({ error: "rate_limited" });
    expect((await send(ctx, {}, PHONE)).status).toBe(201);
    ctx.clock.advance(60 * 60 * 1000);
    expect((await send(ctx)).status).toBe(201);

    for (const bad of [{ from: " " }, { body: "  " }, { notify: "loud" }, { urgent: true }]) {
      expect((await send(ctx, bad)).status).toBe(400);
    }
    expect((await send(ctx, {}, {} as typeof MAC)).status).toBe(401);
  });
});

describe("the hour's limit under parallel creates", () => {
  it("lets exactly the last one through while bodies are still rendering", async () => {
    const ctx = setup();
    for (let i = 1; i < MAX_POSTS_PER_WINDOW; i++) await post(ctx, { notify: "quiet" });
    const results = await Promise.all(
      Array.from({ length: 5 }, () => send(ctx, { body: SHOW, notify: "quiet" })),
    );
    expect(results.map((r) => r.status).toSorted((a, b) => a - b)).toEqual([
      201, 429, 429, 429, 429,
    ]);
  });
});

describe("replyTo and chat", () => {
  const CHAT = {
    number: 3,
    message: 41,
    title: "Usage review",
    url: "https://example.com/chats/3?message=41",
  };

  async function spoken(ctx: Setup) {
    const id = crypto.randomUUID();
    const res = await call(ctx.app, {
      method: "POST",
      path: "/v1/memos/text",
      json: { id, mode: "hermes", startedAt: START, text: "How is usage?" },
    });
    expect(res.status).toBe(202);
    await ctx.runner.idle();
    ctx.clock.advance(1000);
    return id;
  }

  it("puts the post in the memo's conversation, over conversation, and the next turn carries it", async () => {
    const ctx = setup();
    const standing = await post(ctx, { conversation: "usage" });
    const memoId = await spoken(ctx);
    const sent = await post(ctx, { replyTo: memoId, conversation: "usage", body: "It is up." });
    expect(sent.conversationId).toBe(memoId);
    expect(sent.conversationId).not.toBe(standing.conversationId);

    await answer(ctx, memoId, "Why?");
    expect(ctx.hermes.calls.at(-1)?.preface).toContain("It is up.");
  });

  it("falls back to conversation for a memo without one, and is 404 without either", async () => {
    const ctx = setup();
    const { memo } = ctx.store.createTextMemo({
      id: crypto.randomUUID(),
      mode: "hermes",
      device: "iphone",
      startedAt: START,
      text: "Not delivered yet.",
    });
    const standing = await post(ctx, { conversation: "usage" });
    const sent = await post(ctx, { replyTo: memo.id, conversation: "usage" });
    expect(sent.conversationId).toBe(standing.conversationId);
    for (const replyTo of [memo.id, crypto.randomUUID()]) {
      const res = await send(ctx, { replyTo });
      expect(res.status).toBe(404);
      expect(await res.json()).toMatchObject({ error: "not_found" });
    }
  });

  it("does not join a deleted memo's conversation", async () => {
    const ctx = setup();
    const memoId = await spoken(ctx);
    await call(ctx.app, { method: "DELETE", path: `/v1/memos/${memoId}` });
    expect((await send(ctx, { replyTo: memoId })).status).toBe(404);
  });

  it("shows chat on the post's memo and refuses a malformed one", async () => {
    const ctx = setup();
    const sent = await post(ctx, { chat: CHAT });
    const plain = await post(ctx);
    expect((await detail(ctx, sent.conversationId)).memos[0]).toMatchObject({ chat: CHAT });
    expect((await detail(ctx, plain.conversationId)).memos[0]).not.toHaveProperty("chat");
    for (const chat of [
      { ...CHAT, number: 0 },
      { ...CHAT, message: 1.5 },
      { ...CHAT, title: "  " },
      { ...CHAT, url: "ftp://example.com/3" },
      { number: 3, message: 41, title: "No address" },
    ]) {
      expect((await send(ctx, { chat })).status).toBe(400);
    }
  });

  it("replays a key, with or without the new fields, before the memo is read", async () => {
    const ctx = setup();
    const old = await post(ctx, { key: "plain" });
    expect(await (await send(ctx, { key: "plain" })).json()).toEqual(old);
    const memoId = await spoken(ctx);
    const answered = await post(ctx, { key: "answered", replyTo: memoId, chat: CHAT });
    await call(ctx.app, { method: "DELETE", path: `/v1/memos/${memoId}?scope=thread` });
    const again = await send(ctx, { key: "answered", replyTo: memoId, chat: CHAT });
    expect((await send(ctx, { key: "answered", replyTo: memoId })).status).toBe(409);
    // The conversation is deleted with its posts, so the key's post is still there to answer with.
    expect(again.status).toBe(200);
    expect(await again.json()).toEqual(answered);
  });
});

describe("POST /v1/threads/:id/read", () => {
  it("sets the mark every device shares, and a later post is unread again", async () => {
    const ctx = setup();
    const changes: unknown[] = [];
    ctx.posts.subscribe((change) => changes.push(change));
    const sent = await post(ctx, { conversation: "usage" });
    await post(ctx, { conversation: "usage" });
    expect((await detail(ctx, sent.conversationId, MAC)).thread.unread).toBe(2);

    const res = await read(ctx, sent.conversationId);
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ id: sent.conversationId, unread: 0 });
    expect((await detail(ctx, sent.conversationId, MAC)).thread.unread).toBe(0);
    // Nothing was unread: no second event.
    expect((await read(ctx, sent.conversationId, MAC)).status).toBe(200);
    expect(changes).toEqual([
      { threadId: sent.conversationId, unread: 1 },
      { threadId: sent.conversationId, unread: 2 },
      { threadId: sent.conversationId, unread: 0 },
    ]);

    await post(ctx, { conversation: "usage" });
    expect((await detail(ctx, sent.conversationId)).thread.unread).toBe(1);
  });

  it("is 404 for an unknown conversation", async () => {
    expect((await read(setup(), "nope")).status).toBe(404);
  });
});

describe("answering a post", () => {
  it("opens the Hermes session with the posts, then carries only the ones since", async () => {
    const ctx = setup();
    const sent = await post(ctx, { conversation: "usage", body: `Costs.\n\n${TABLE}\n\n${SHOW}` });
    await post(ctx, { conversation: "usage", from: "Jobs", body: "And one more." });
    await answer(ctx, sent.conversationId, "Why is two higher?");

    const [first] = ctx.hermes.calls;
    expect(first).toMatchObject({
      threadId: sent.conversationId,
      transcript: "Why is two higher?",
      openSession: true,
    });
    expect(first?.preface).toStartWith(POSTS_HEADING);
    expect(first?.preface).toContain(`### Reports, ${sent.createdAt}\n\nCosts.`);
    expect(first?.preface).toContain(TABLE);
    expect(first?.preface).toContain(SHOW);
    expect(first?.preface).toContain("### Jobs, ");

    await answer(ctx, sent.conversationId, "And now?");
    expect(ctx.hermes.calls[1]?.preface).toBeUndefined();
    expect(ctx.hermes.calls[1]?.openSession).toBeUndefined();

    await post(ctx, { conversation: "usage", body: "Third." });
    await answer(ctx, sent.conversationId, "Third one?");
    expect(ctx.hermes.calls[2]?.preface).toContain("Third.");
    expect(ctx.hermes.calls[2]?.preface).not.toContain("And one more.");

    const thread = await detail(ctx, sent.conversationId);
    expect(thread.messages.map((m) => m.role)).toEqual([
      "agent",
      "agent",
      "user",
      "assistant",
      "user",
      "assistant",
      "agent",
      "user",
      "assistant",
    ]);
    expect(thread.thread.title).toBe("Costs.");
  });

  it("does not repeat the posts to an answer queued behind one whose reply is not committed yet", async () => {
    const ctx = setup();
    const sent = await post(ctx, { conversation: "usage" });
    const answers = ["First.", "Second."].map(
      (text) =>
        ctx.store.createTextMemo({
          id: crypto.randomUUID(),
          mode: "hermes",
          device: "iphone",
          startedAt: START,
          text,
          threadId: sent.conversationId,
        }).memo,
    );
    const hermes = fakeDestination({ sessionPerMemo: true });
    const { act } = createStepHandlers({
      store: ctx.store,
      audio: fakeAudio(),
      destination: hermes,
      notifier: fakeNotifier(),
    });
    // Neither reply is committed: the handler only returns its patch.
    for (const memo of answers) await act?.({ memo, whileWaiting: (wait) => wait });

    expect(hermes.calls.map((c) => c.preface !== undefined)).toEqual([true, false]);
    expect(hermes.calls.map((c) => c.openSession)).toEqual([true, undefined]);
  });

  it("deletes and restores a posted conversation as one", async () => {
    const ctx = setup();
    const sent = await post(ctx, { conversation: "usage" });
    await post(ctx, { conversation: "usage" });
    const path = `/v1/memos/${sent.id}`;
    expect((await call(ctx.app, { method: "DELETE", path: `${path}?scope=thread` })).status).toBe(
      200,
    );
    const list = await call(ctx.app, { path: "/v1/threads" });
    expect(((await list.json()) as { items: unknown[] }).items).toEqual([]);
    await call(ctx.app, { method: "POST", path: `${path}/restore?scope=thread` });
    expect((await detail(ctx, sent.conversationId)).messages).toHaveLength(2);
  });

  it("leaves posts out of the stats", async () => {
    const ctx = setup();
    await post(ctx);
    const res = await call(ctx.app, { path: "/v1/stats" });
    expect(((await res.json()) as { perDay: unknown[] }).perDay).toEqual([]);
  });
});
