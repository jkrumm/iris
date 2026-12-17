import { describe, expect, it } from "bun:test";
import { MAX_TOPICS } from "../topic/topic.js";
import { call, PHONE, testApp } from "./test-support.js";

type Json = {
  id?: string;
  items?: Json[];
  error?: string;
  count?: number;
} & Record<string, unknown>;
type Ctx = ReturnType<typeof testApp>;

const json = async (res: Response) => (await res.json()) as Json;

const createTopic = async (ctx: Ctx, body: Json) => {
  ctx.clock.advance(1000);
  const res = await call(ctx.app, {
    method: "POST",
    path: "/v1/topics",
    json: body,
    headers: PHONE,
  });
  expect(res.status).toBe(201);
  return (await json(res)) as { id: string; name: string; emoji: string; order: number };
};

const listTopics = async (ctx: Ctx) => {
  const res = await call(ctx.app, { path: "/v1/topics", headers: PHONE });
  expect(res.status).toBe(200);
  return ((await json(res)).items ?? []) as Json[];
};

const getMemo = async (ctx: Ctx, id: string) =>
  json(await call(ctx.app, { path: `/v1/memos/${id}`, headers: PHONE }));

const file = (ctx: Ctx, topicId: string, memoId: string) =>
  call(ctx.app, { method: "PUT", path: `/v1/topics/${topicId}/items/${memoId}`, headers: PHONE });

const takeOut = (ctx: Ctx, topicId: string, memoId: string) =>
  call(ctx.app, {
    method: "DELETE",
    path: `/v1/topics/${topicId}/items/${memoId}`,
    headers: PHONE,
  });

let counter = 0;
const nextId = () => `00000000-0000-4000-8000-${String(++counter).padStart(12, "0")}`;

/** A typed memo; with `thread` it is a turn of that Hermes thread, without it the first turn, which opens a session of its own. */
function memo(ctx: Ctx, params: { thread?: string; at?: string } = {}) {
  const id = nextId();
  ctx.clock.advance(1000);
  ctx.memos.createTextMemo({
    id,
    mode: "auto",
    device: "iphone",
    startedAt: "2026-01-01T00:00:00.000Z",
    text: "hello",
    threadId: params.thread,
  });
  if (params.thread === undefined) {
    ctx.store.markStepStarted({ id, step: "act" });
    ctx.store.completeStep({
      id,
      step: "act",
      from: "transcribed",
      to: "acted",
      patch: { thread: { id, kind: "hermes", title: "chat" } },
    });
  }
  return id;
}

describe("topics", () => {
  it("creates a topic with its defaults and lists it with count and last activity", async () => {
    const ctx = testApp();
    const topic = await createTopic(ctx, { name: "  Lisbon   trip " });
    expect(topic).toMatchObject({ name: "Lisbon trip", emoji: "📁", order: 0 });
    const second = await createTopic(ctx, { name: "House project", emoji: "🏠" });
    expect(second.order).toBe(1);
    expect(await listTopics(ctx)).toEqual([
      { ...topic, count: 0, lastActivityAt: null },
      { ...second, count: 0, lastActivityAt: null },
    ]);
  });

  it("sorts by order, then creation", async () => {
    const ctx = testApp();
    const a = await createTopic(ctx, { name: "a", order: 5 });
    const b = await createTopic(ctx, { name: "b", order: 2 });
    const c = await createTopic(ctx, { name: "c", order: 2 });
    expect((await listTopics(ctx)).map((t) => t.id)).toEqual([b.id, c.id, a.id]);
  });

  it("renames, re-icons and re-orders; a name is unique ignoring case", async () => {
    const ctx = testApp();
    const a = await createTopic(ctx, { name: "Trip" });
    const b = await createTopic(ctx, { name: "House" });
    const patch = (id: string, body: Json) =>
      call(ctx.app, { method: "PATCH", path: `/v1/topics/${id}`, json: body, headers: PHONE });
    const renamed = await patch(a.id, { name: "Lisbon", emoji: "🧳", order: 9 });
    expect(renamed.status).toBe(200);
    expect(await json(renamed)).toMatchObject({ id: a.id, name: "Lisbon", emoji: "🧳", order: 9 });
    expect((await patch(a.id, { name: "house" })).status).toBe(409);
    expect((await patch(b.id, { name: "HOUSE" })).status).toBe(200);
    expect((await patch("missing", { name: "x" })).status).toBe(404);
    expect((await patch(a.id, {})).status).toBe(400);
    expect((await patch(a.id, { colour: "red" })).status).toBe(400);
  });

  it("refuses a bad name, a bad emoji, a duplicate and a 41st topic", async () => {
    const ctx = testApp();
    const post = (body: Json) =>
      call(ctx.app, { method: "POST", path: "/v1/topics", json: body, headers: PHONE });
    expect((await post({ name: "   " })).status).toBe(400);
    expect((await post({ name: "x".repeat(41) })).status).toBe(400);
    expect((await post({ name: "ok", emoji: "ab" })).status).toBe(400);
    expect((await post({ name: "ok", emoji: "🧳🏠" })).status).toBe(400);
    expect((await post({ name: "Café", emoji: "👨‍👩‍👧" })).status).toBe(201);
    expect((await post({ name: "x".repeat(40) })).status).toBe(201);
    expect((await post({ name: "café" })).status).toBe(409);
    for (let i = 2; i < MAX_TOPICS; i++) expect((await post({ name: `t${i}` })).status).toBe(201);
    const over = await post({ name: "one too many" });
    expect(over.status).toBe(409);
    expect((await json(over)).error).toBe("conflict");
  });

  it("files a whole conversation, counts it once and lists it by topic", async () => {
    const ctx = testApp();
    const topic = await createTopic(ctx, { name: "Trip" });
    const first = memo(ctx);
    const second = memo(ctx, { thread: first });
    const other = memo(ctx);
    expect((await file(ctx, topic.id, second)).status).toBe(204);

    expect(await getMemo(ctx, first)).toMatchObject({ topicId: topic.id });
    expect(await getMemo(ctx, second)).toMatchObject({ topicId: topic.id });
    expect(await getMemo(ctx, other)).not.toHaveProperty("topicId");
    const [listed] = await listTopics(ctx);
    expect(listed).toMatchObject({
      count: 1,
      lastActivityAt: ctx.store.getMemo(second)?.createdAt,
    });

    const all = await json(
      await call(ctx.app, { path: `/v1/memos?topic=${topic.id}`, headers: PHONE }),
    );
    expect((all.items as Json[]).map((m) => m.id)).toEqual([second, first]);
    const collapsed = await json(
      await call(ctx.app, {
        path: `/v1/memos?topic=${topic.id}&collapse=thread`,
        headers: PHONE,
      }),
    );
    expect((collapsed.items as Json[]).map((m) => m.id)).toEqual([second]);
    const none = await json(await call(ctx.app, { path: "/v1/memos?topic=nope", headers: PHONE }));
    expect(none.items).toEqual([]);
  });

  it("files a memo without a thread alone, and a new turn into a filed thread joins it", async () => {
    const ctx = testApp();
    const topic = await createTopic(ctx, { name: "Trip" });
    const first = memo(ctx);
    await file(ctx, topic.id, first);
    const next = memo(ctx, { thread: first });
    expect(await getMemo(ctx, next)).toMatchObject({ topicId: topic.id });

    const transcript = nextId();
    ctx.memos.createTextMemo({
      id: transcript,
      mode: "transcribe",
      device: "iphone",
      startedAt: "2026-01-01T00:00:00.000Z",
      text: "a dictation",
    });
    expect((await file(ctx, topic.id, transcript)).status).toBe(204);
    expect(await getMemo(ctx, transcript)).toMatchObject({ topicId: topic.id });
    expect((await listTopics(ctx))[0]).toMatchObject({ count: 2 });
  });

  it("moves a conversation to another topic and takes it out again", async () => {
    const ctx = testApp();
    const a = await createTopic(ctx, { name: "A" });
    const b = await createTopic(ctx, { name: "B" });
    const first = memo(ctx);
    const second = memo(ctx, { thread: first });
    await file(ctx, a.id, first);
    expect((await file(ctx, b.id, second)).status).toBe(204);
    expect(await getMemo(ctx, first)).toMatchObject({ topicId: b.id });
    expect((await listTopics(ctx)).map((t) => t.count)).toEqual([0, 1]);

    expect((await takeOut(ctx, a.id, first)).status).toBe(204);
    expect(await getMemo(ctx, first)).toMatchObject({ topicId: b.id });
    expect((await takeOut(ctx, b.id, first)).status).toBe(204);
    expect(await getMemo(ctx, first)).not.toHaveProperty("topicId");
    expect(await getMemo(ctx, second)).not.toHaveProperty("topicId");
    expect((await listTopics(ctx)).map((t) => t.count)).toEqual([0, 0]);
  });

  it("answers 404 for an unknown topic, an unknown memo and a deleted memo", async () => {
    const ctx = testApp();
    const topic = await createTopic(ctx, { name: "Trip" });
    const id = memo(ctx);
    expect((await file(ctx, "nope", id)).status).toBe(404);
    expect((await file(ctx, topic.id, nextId())).status).toBe(404);
    expect((await takeOut(ctx, "nope", id)).status).toBe(404);
    expect((await takeOut(ctx, topic.id, nextId())).status).toBe(404);
    ctx.store.markDeleted({ id, at: ctx.clock.now().toISOString() });
    expect((await file(ctx, topic.id, id)).status).toBe(404);
  });

  it("deleting a topic frees its conversations and deletes none", async () => {
    const ctx = testApp();
    const topic = await createTopic(ctx, { name: "Trip" });
    const first = memo(ctx);
    const second = memo(ctx, { thread: first });
    await file(ctx, topic.id, first);
    const res = await call(ctx.app, {
      method: "DELETE",
      path: `/v1/topics/${topic.id}`,
      headers: PHONE,
    });
    expect(res.status).toBe(204);
    expect(await listTopics(ctx)).toEqual([]);
    for (const id of [first, second]) {
      const read = await getMemo(ctx, id);
      expect(read).toMatchObject({ id });
      expect(read).not.toHaveProperty("topicId");
      expect(read).not.toHaveProperty("deletedAt");
    }
    const again = await call(ctx.app, {
      method: "DELETE",
      path: `/v1/topics/${topic.id}`,
      headers: PHONE,
    });
    expect(again.status).toBe(404);
  });

  it("creates a memo already filed, and keeps a continuation where its thread is", async () => {
    const ctx = testApp();
    const topic = await createTopic(ctx, { name: "Trip" });
    const id = nextId();
    const body = {
      id,
      mode: "auto",
      startedAt: "2026-01-01T00:00:00.000Z",
      text: "hello",
      topicId: topic.id,
    };
    const create = (json: Json) =>
      call(ctx.app, { method: "POST", path: "/v1/memos/text", json, headers: PHONE });
    const res = await create(body);
    expect(res.status).toBe(202);
    expect(await json(res)).toMatchObject({ id, topicId: topic.id });
    expect((await listTopics(ctx))[0]).toMatchObject({ count: 1 });

    // A replay changes nothing, even when the topic is gone by then.
    await call(ctx.app, { method: "DELETE", path: `/v1/topics/${topic.id}`, headers: PHONE });
    expect((await create(body)).status).toBe(202);
    expect((await create({ ...body, id: nextId() })).status).toBe(404);

    const recording = await call(ctx.app, {
      method: "POST",
      path: "/v1/memos",
      json: { id: nextId(), mode: "auto", startedAt: "2026-01-01T00:00:00.000Z", topicId: "nope" },
      headers: PHONE,
    });
    expect(recording.status).toBe(404);
  });

  it("a suggestion is filed with one tap, or turned down for good", async () => {
    const ctx = testApp();
    const topic = await createTopic(ctx, { name: "Trip" });
    const other = await createTopic(ctx, { name: "House" });
    const id = memo(ctx);
    expect(ctx.topics.choices(id).map((t) => t.name)).toEqual(["Trip", "House"]);
    expect(ctx.topics.suggest({ memoId: id, name: " trip " })).toBe(true);
    expect(await getMemo(ctx, id)).toMatchObject({ suggestedTopic: topic.id });
    expect(ctx.topics.choices(id)).toEqual([]);

    // Taking out a topic that is not the suggestion does nothing.
    expect((await takeOut(ctx, other.id, id)).status).toBe(204);
    expect(await getMemo(ctx, id)).toMatchObject({ suggestedTopic: topic.id });

    expect((await takeOut(ctx, topic.id, id)).status).toBe(204);
    const turned = await getMemo(ctx, id);
    expect(turned).not.toHaveProperty("suggestedTopic");
    expect(turned).not.toHaveProperty("topicId");
    expect(ctx.topics.choices(id)).toEqual([]);
    expect(ctx.topics.suggest({ memoId: id, name: "Trip" })).toBe(false);

    const accepted = memo(ctx);
    ctx.topics.suggest({ memoId: accepted, name: "House" });
    expect((await file(ctx, other.id, accepted)).status).toBe(204);
    const filed = await getMemo(ctx, accepted);
    expect(filed).toMatchObject({ topicId: other.id });
    expect(filed).not.toHaveProperty("suggestedTopic");
  });

  it("withdraws a suggestion when its topic is deleted", async () => {
    const ctx = testApp();
    const topic = await createTopic(ctx, { name: "Trip" });
    const id = memo(ctx);
    ctx.topics.suggest({ memoId: id, name: "Trip" });
    await call(ctx.app, { method: "DELETE", path: `/v1/topics/${topic.id}`, headers: PHONE });
    expect(await getMemo(ctx, id)).not.toHaveProperty("suggestedTopic");
  });

  it("is behind the device token", async () => {
    const ctx = testApp();
    const res = await call(ctx.app, { path: "/v1/topics", headers: {} });
    expect(res.status).toBe(401);
  });
});
