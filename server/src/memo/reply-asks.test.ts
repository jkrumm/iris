import { describe, expect, it } from "bun:test";
import { ASK_RETENTION_MS } from "../ask/ask.js";
import type { AskService } from "../ask/service.js";
import { sampleAsk } from "../ask/test-support.js";
import { createAskPushes } from "../notify/asks.js";
import { createStepHandlers } from "../pipeline/steps.js";
import { call, MAC, PHONE, testApp } from "../http/test-support.js";
import type { Delivery, Destination } from "../ports/destination.js";
import {
  FAKE_META,
  fakeAssetStore,
  fakeDiagramRenderer,
  fakeNotifier,
  fakeSummarizer,
} from "../ports/fakes.js";
import { threadTitle } from "./memo.js";
import { answerMemoId, createReplyAsks, extractReplyAsk, readAskFence } from "./reply-asks.js";
import type { MemoService } from "./service.js";
import type { MemoStore } from "./store.js";
import { createReplyAssets } from "./reply-assets.js";
import { captureLogs, fakeAudio } from "./test-support.js";

const ASK = {
  question: "Soll ich den Release starten?",
  options: [
    { id: "yes", label: "Ja", recommended: true },
    { id: "no", label: "Nein" },
  ],
};
const fence = (body: unknown = ASK) =>
  "```iris-ask\n" + (typeof body === "string" ? body : JSON.stringify(body)) + "\n```";
const REPLY = `Der Release ist bereit.\n\n${fence()}`;

type Json = Record<string, unknown>;

/** Answers with the next of `replies` (then "ok"), in the session of the thread it continues, else "session-1". */
function scripted(replies: string[]) {
  const calls: Parameters<Destination["deliver"]>[0][] = [];
  const destination: Destination = {
    stop: async () => "not_running",
    async deliver(params) {
      calls.push(params);
      const ref = params.threadId ?? "session-1";
      const delivery: Delivery = {
        ref,
        replyText: replies.shift() ?? "ok",
        meta: FAKE_META,
        thread: { id: ref, kind: "hermes", title: threadTitle(params.transcript) },
      };
      return delivery;
    },
  };
  return { destination, calls };
}

function setup(replies: string[] = [REPLY]) {
  const { destination, calls } = scripted(replies);
  const notifier = fakeNotifier();
  // `notify` fails while `broken` is set: a memo that failed there can be retried from `act`.
  const state = { broken: false };
  const flaky = {
    ...notifier,
    notify: async (params: Parameters<typeof notifier.notify>[0]) => {
      if (state.broken) throw new Error("push refused");
      return notifier.notify(params);
    },
  };
  const assets = fakeAssetStore();
  const t = testApp({
    assets,
    handlers: (store, { replyAsks }) =>
      createStepHandlers({
        store,
        audio: fakeAudio(),
        destination,
        summarizer: fakeSummarizer(),
        replyAssets: createReplyAssets({
          store,
          assets,
          renderer: fakeDiagramRenderer(),
          onCommitted: replyAsks.sync,
        }),
        notifier: flaky,
        replyAsks,
      }),
  });
  t.devices.registerDevice({ device: "macbook", name: "Mac", platform: "macos" });

  const turn = async (params: { text: string; threadId?: string }) => {
    const id = crypto.randomUUID();
    const res = await call(t.app, {
      method: "POST",
      path: "/v1/memos/text",
      json: { id, mode: "auto", startedAt: "2026-01-01T00:00:00.000Z", ...params },
    });
    expect(res.status).toBe(202);
    await call(t.app, { path: `/v1/memos/${id}/result?wait=5` });
    return id;
  };
  const memo = async (id: string) =>
    (await (await call(t.app, { path: `/v1/memos/${id}` })).json()) as Json;
  const ask = async (id: string) => call(t.app, { path: `/v1/asks/${id}` });
  const openAsks = async () =>
    ((await (await call(t.app, { path: "/v1/asks?state=open" })).json()) as { items: Json[] })
      .items;
  const answer = (id: string, json: Json) =>
    call(t.app, { method: "POST", path: `/v1/asks/${id}/answer`, json, headers: MAC });
  return { ...t, notifier, state, calls, turn, memo, ask, openAsks, answer };
}

describe("reply fence", () => {
  it("reads the question, context, options and text of a valid fence", () => {
    const read = readAskFence({
      info: "",
      source: JSON.stringify({ ...ASK, context: "Alle Checks sind grün.", text: "optional" }),
    });
    expect(read).toEqual({
      ok: true,
      input: { from: "Hermes", ...ASK, context: "Alle Checks sind grün.", text: "optional" },
    });
  });

  it.each([
    ["an info string", { info: "title=x", source: JSON.stringify(ASK) }, "bad_info"],
    ["not JSON", { info: "", source: "{ nope" }, "bad_json"],
    [
      "a key the contract does not carry",
      { info: "", source: JSON.stringify({ ...ASK, url: "https://example.com" }) },
      "bad_spec",
    ],
    [
      "an attachment",
      {
        info: "",
        source: JSON.stringify({
          ...ASK,
          attachment: { format: "markdown", title: "a", content: "b" },
        }),
      },
      "bad_spec",
    ],
    [
      "a question without the cap",
      { info: "", source: JSON.stringify({ ...ASK, question: `${"x".repeat(160)}?` }) },
      "bad_spec",
    ],
    [
      "a question that is no question",
      { info: "", source: JSON.stringify({ ...ASK, question: "Release starten" }) },
      "bad_ask",
    ],
    [
      "one option",
      { info: "", source: JSON.stringify({ ...ASK, options: [{ id: "yes", label: "Ja" }] }) },
      "bad_ask",
    ],
    [
      "no option and no free answer",
      { info: "", source: JSON.stringify({ question: "Was nun?" }) },
      "bad_ask",
    ],
    ["a source over the cap", { info: "", source: " ".repeat(16 * 1024 + 1) }, "too_large"],
  ])("refuses %s", (_name, fenceOf, reason) => {
    expect(readAskFence(fenceOf)).toMatchObject({ ok: false, reason });
  });

  it("takes a free answer without options", () => {
    expect(
      readAskFence({
        info: "",
        source: JSON.stringify({ question: "Was nun?", text: "required" }),
      }),
    ).toMatchObject({ ok: true });
  });

  it("keeps an invalid fence and every one after the first as code, and logs why", async () => {
    const { lines } = await captureLogs(async () => {
      expect(extractReplyAsk({ memoId: "m1", replyText: `a\n\n${fence("{ nope")}` })).toBeNull();
      expect(
        extractReplyAsk({ memoId: "m2", replyText: `${fence()}\n\n${fence()}` }),
      ).toMatchObject({
        question: ASK.question,
      });
      expect(extractReplyAsk({ memoId: "m3", replyText: "no fence" })).toBeNull();
    });
    expect(lines.filter((l) => l["event"] === "reply.ask_invalid")).toEqual([
      expect.objectContaining({ memo_id: "m1", index: 0, reason: "bad_json" }),
      expect.objectContaining({ memo_id: "m2", index: 1, reason: "second" }),
    ]);
  });

  it("derives the answer's memo id from the ask, UUID-shaped", () => {
    expect(answerMemoId("ask-1")).toMatch(/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/);
    expect(answerMemoId("ask-1")).toBe(answerMemoId("ask-1"));
    expect(answerMemoId("ask-1")).not.toBe(answerMemoId("ask-2"));
  });
});

describe("a question in a reply", () => {
  it("becomes an ask of the conversation, and its answer is the next turn", async () => {
    const t = setup();
    const id = await t.turn({ text: "Ist der Release fertig?" });

    const detail = await t.memo(id);
    const ref = detail["replyAsk"] as { askId: string; index: number };
    expect(ref.index).toBe(0);
    const ask = (await (await t.ask(ref.askId)).json()) as Json;
    expect(ask).toMatchObject({
      origin: "reply",
      from: "Hermes",
      question: ASK.question,
      memoId: id,
      threadId: "session-1",
      state: "open",
    });
    expect((await t.openAsks()).map((a) => a["id"])).toEqual([ref.askId]);
    // The reply keeps its fence: the client swaps it for the card.
    expect(detail["replyText"]).toBe(REPLY);

    const answered = await t.answer(ref.askId, { option: "yes", text: "nur heute" });
    expect(answered.status).toBe(200);
    expect(await answered.json()).toMatchObject({ state: "answered" });

    const next = await call(t.app, {
      path: `/v1/memos/${answerMemoId(ref.askId)}/result?wait=5`,
    });
    expect(next.status).toBe(200);
    expect(await next.json()).toMatchObject({
      typed: true,
      transcript: "Ja\nnur heute",
      threadId: "session-1",
      device: "macbook",
      state: "notified",
    });
    expect(t.calls.map((c) => [c.transcript, c.threadId])).toEqual([
      ["Ist der Release fertig?", undefined],
      ["Ja\nnur heute", "session-1"],
    ]);

    // The same answer again is the same turn.
    expect((await t.answer(ref.askId, { option: "yes", text: "nur heute" })).status).toBe(200);
    expect(t.calls).toHaveLength(2);
    expect((await t.answer(ref.askId, { option: "no" })).status).toBe(409);
  });

  it("takes a free text alone as the turn's text", async () => {
    const t = setup([fence({ question: "Was soll ich tun?", text: "required" })]);
    const id = await t.turn({ text: "Hilf mir." });
    const ref = (await t.memo(id))["replyAsk"] as { askId: string };
    expect((await t.answer(ref.askId, { text: "Mach den Release." })).status).toBe(200);
    await call(t.app, { path: `/v1/memos/${answerMemoId(ref.askId)}/result?wait=5` });
    expect(t.calls[1]?.transcript).toBe("Mach den Release.");
  });

  it("stays a code block when the fence is invalid, and the memo has no ask", async () => {
    const t = setup([`Hallo\n\n${fence("{ nope")}`]);
    const { lines } = await captureLogs(async () => {
      const id = await t.turn({ text: "Hallo?" });
      const detail = await t.memo(id);
      expect(detail["replyAsk"]).toBeUndefined();
      expect(detail["state"]).toBe("notified");
    });
    expect(
      lines.some((l) => l["event"] === "reply.ask_invalid" && l["reason"] === "bad_json"),
    ).toBe(true);
    expect(await t.openAsks()).toEqual([]);
  });

  it("makes an ask of the first fence only; the second stays a code block", async () => {
    const t = setup([`${fence()}\n\n${fence({ question: "Und danach?", options: ASK.options })}`]);
    const id = await t.turn({ text: "Los?" });
    const open = await t.openAsks();
    expect(open).toHaveLength(1);
    expect(open[0]).toMatchObject({ question: ASK.question });
    expect(((await t.memo(id))["replyAsk"] as { index: number }).index).toBe(0);
  });

  const speak = async (t: ReturnType<typeof setup>) => {
    const id = crypto.randomUUID();
    const res = await call(t.app, {
      method: "POST",
      path: "/v1/memos",
      json: { id, mode: "auto", startedAt: "2026-01-01T00:01:00.000Z", threadId: "session-1" },
    });
    expect(res.status).toBe(201);
    return id;
  };
  const complete = async (t: ReturnType<typeof setup>, id: string) => {
    const segment = await t.app.handle(
      new Request(`http://localhost/v1/memos/${id}/segments/0`, {
        method: "PUT",
        headers: { ...MAC, "content-type": "application/octet-stream" },
        body: new Uint8Array([1, 2, 3]),
      }),
    );
    expect(segment.status).toBeLessThan(300);
    const res = await call(t.app, {
      method: "POST",
      path: `/v1/memos/${id}/complete`,
      json: { segmentCount: 1 },
    });
    expect(res.status).toBeLessThan(300);
  };

  it("is withdrawn by a spoken follow-up once it is complete, not when its take starts", async () => {
    const t = setup();
    const id = await t.turn({ text: "Ist der Release fertig?" });
    const ref = (await t.memo(id))["replyAsk"] as { askId: string };

    const spoken = await speak(t);
    expect(await (await t.ask(ref.askId)).json()).toMatchObject({ state: "open" });
    await complete(t, spoken);
    expect(await (await t.ask(ref.askId)).json()).toMatchObject({ state: "withdrawn" });
    // A withdrawn ask takes no answer and makes no turn.
    expect((await t.answer(ref.askId, { option: "yes" })).status).toBe(409);
    const made = await call(t.app, { path: `/v1/memos/${answerMemoId(ref.askId)}` });
    expect(made.status).toBe(404);
  });

  it("stays open when a typed turn asked it while the voice reply was being recorded", async () => {
    const t = setup([REPLY, REPLY]);
    await t.turn({ text: "Ist der Release fertig?" });
    const spoken = await speak(t);
    const typed = await t.turn({ text: "Und die Doku?", threadId: "session-1" });
    const ref = (await t.memo(typed))["replyAsk"] as { askId: string };
    await complete(t, spoken);
    expect(await (await t.ask(ref.askId)).json()).toMatchObject({ state: "open" });
  });

  it("stays open when the voice reply is thrown away", async () => {
    const t = setup();
    const id = await t.turn({ text: "Ist der Release fertig?" });
    const ref = (await t.memo(id))["replyAsk"] as { askId: string };

    const spoken = await speak(t);
    const deleted = await call(t.app, { method: "DELETE", path: `/v1/memos/${spoken}` });
    expect(deleted.status).toBe(200);
    expect(await (await t.ask(ref.askId)).json()).toMatchObject({ state: "open" });
  });

  it("is made by a reply that commits while a voice reply is still being recorded", async () => {
    const t = setup([REPLY, REPLY]);
    t.state.broken = true;
    const id = await t.turn({ text: "Ist der Release fertig?" });
    t.state.broken = false;
    await speak(t);
    await call(t.app, { method: "POST", path: `/v1/memos/${id}/retry`, json: { from: "act" } });
    await call(t.app, { path: `/v1/memos/${id}/result?wait=5` });
    expect(await t.openAsks()).toHaveLength(1);
  });

  it("is withdrawn by a typed turn that does not answer it, not by the one that does", async () => {
    const t = setup();
    const id = await t.turn({ text: "Ist der Release fertig?" });
    const ref = (await t.memo(id))["replyAsk"] as { askId: string };
    await t.turn({ text: "Ach, vergiss es.", threadId: "session-1" });
    expect(await (await t.ask(ref.askId)).json()).toMatchObject({ state: "withdrawn" });
    expect(await t.openAsks()).toEqual([]);
  });

  it("is refused, and stays open, when the next turn cannot be created", async () => {
    const t = setup();
    const id = await t.turn({ text: "Ist der Release fertig?" });
    const ref = (await t.memo(id))["replyAsk"] as { askId: string };
    // The conversation is gone: nothing can be continued.
    const { asks } = t;
    const orphan = asks.create({
      caller: "reply",
      key: "memo:orphan",
      input: { from: "Hermes", ...ASK },
      link: { memoId: id, threadId: "missing" },
    }).ask;
    const res = await t.answer(orphan.id, { option: "yes" });
    expect(res.status).toBe(404);
    expect(asks.get(orphan.id).state).toBe("open");
    expect(t.calls).toHaveLength(1);
    expect(await (await t.ask(ref.askId)).json()).toMatchObject({ state: "open" });
  });

  it("is withdrawn when its memo is deleted", async () => {
    const t = setup();
    const id = await t.turn({ text: "Ist der Release fertig?" });
    const ref = (await t.memo(id))["replyAsk"] as { askId: string };
    const deleted = await call(t.app, { method: "DELETE", path: `/v1/memos/${id}` });
    expect(deleted.status).toBe(200);
    expect(await (await t.ask(ref.askId)).json()).toMatchObject({ state: "withdrawn" });
    expect(await t.openAsks()).toEqual([]);
  });

  it("is withdrawn by the sweep once its memo is gone for another reason", async () => {
    const t = setup();
    const id = await t.turn({ text: "Ist der Release fertig?" });
    const ref = (await t.memo(id))["replyAsk"] as { askId: string };
    t.store.markDeleted({ id, at: "2026-01-01T00:00:00.000Z" });
    expect(t.asks.get(ref.askId).state).toBe("open");
    t.asks.sweep();
    expect(t.asks.get(ref.askId).state).toBe("withdrawn");
  });

  it("leaves one ask after a retry from act", async () => {
    const t = setup([REPLY, REPLY]);
    t.state.broken = true;
    const id = await t.turn({ text: "Ist der Release fertig?" });
    expect((await t.memo(id))["state"]).toBe("failed");
    const first = (await t.memo(id))["replyAsk"] as { askId: string };
    expect(await t.openAsks()).toHaveLength(1);

    t.state.broken = false;
    const retried = await call(t.app, {
      method: "POST",
      path: `/v1/memos/${id}/retry`,
      json: { from: "act" },
    });
    expect(retried.status).toBe(202);
    // The old reply and its ask are gone at once.
    expect((await t.ask(first.askId)).status).toBe(404);
    await call(t.app, { path: `/v1/memos/${id}/result?wait=5` });

    const open = await t.openAsks();
    expect(open).toHaveLength(1);
    expect(open[0]?.["id"]).not.toBe(first.askId);
    expect(((await t.memo(id))["replyAsk"] as { askId: string }).askId).toBe(
      open[0]?.["id"] as string,
    );
  });

  it("is dropped by a retry whose new reply has no fence", async () => {
    const t = setup([REPLY, "Nur Text."]);
    t.state.broken = true;
    const id = await t.turn({ text: "Ist der Release fertig?" });
    t.state.broken = false;
    await call(t.app, { method: "POST", path: `/v1/memos/${id}/retry`, json: { from: "act" } });
    await call(t.app, { path: `/v1/memos/${id}/result?wait=5` });
    expect(await t.openAsks()).toEqual([]);
    expect((await t.memo(id))["replyAsk"]).toBeUndefined();
  });

  it("makes no ask for a reply that is no longer the newest turn", async () => {
    const t = setup([REPLY, "ok", REPLY]);
    t.state.broken = true;
    const first = await t.turn({ text: "Ist der Release fertig?" });
    t.state.broken = false;
    // A later turn exists before the first one is retried.
    await t.turn({ text: "Noch etwas.", threadId: "session-1" });
    await call(t.app, { method: "POST", path: `/v1/memos/${first}/retry`, json: { from: "act" } });
    await call(t.app, { path: `/v1/memos/${first}/result?wait=5` });
    expect(await t.openAsks()).toEqual([]);
  });

  it("goes out as one notification: the memo's alert carries the ask, no ask push follows", async () => {
    const t = setup();
    const pushes = createAskPushes({ asks: t.asks, notifier: t.notifier, clock: t.clock });
    try {
      const id = await t.turn({ text: "Ist der Release fertig?" });
      const ref = (await t.memo(id))["replyAsk"] as { askId: string };
      await pushes.idle();
      expect(t.notifier.askAlerts).toEqual([]);
      expect(t.notifier.calls).toHaveLength(1);
      expect(t.notifier.calls[0]?.ask).toMatchObject({ ask: { id: ref.askId }, badge: 1 });

      // An ask a sender puts with POST /asks is still announced by its own push.
      t.asks.create({ caller: "builder", key: "k", input: { from: "builder", ...ASK } });
      await pushes.idle();
      expect(t.notifier.askAlerts).toHaveLength(1);

      // Closing a reply ask clears its banner like any other.
      await t.answer(ref.askId, { option: "no" });
      await pushes.idle();
      expect(t.notifier.askClosings.map((c) => c.id)).toContain(ref.askId);
    } finally {
      pushes.stop();
    }
  });

  it("is announced by the memo's own alert when it is no longer open at notify", async () => {
    const t = setup();
    t.state.broken = true;
    const id = await t.turn({ text: "Ist der Release fertig?" });
    const ref = (await t.memo(id))["replyAsk"] as { askId: string };
    await t.answer(ref.askId, { option: "no" });
    t.state.broken = false;
    await call(t.app, { method: "POST", path: `/v1/memos/${id}/retry`, json: { from: "notify" } });
    await call(t.app, { path: `/v1/memos/${id}/result?wait=5` });
    expect(t.notifier.calls.at(-1)?.ask).toBeUndefined();
  });
});

describe("the ask of a reply outlives its closing", () => {
  it("is kept past the retention while its memo exists, and goes with it", async () => {
    const t = setup();
    const id = await t.turn({ text: "Ist der Release fertig?" });
    const ref = (await t.memo(id))["replyAsk"] as { askId: string };
    await t.answer(ref.askId, { option: "no" });
    t.clock.advance(ASK_RETENTION_MS + 60_000);
    t.asks.sweep();
    expect(((await t.memo(id))["replyAsk"] as { askId: string }).askId).toBe(ref.askId);
    expect(t.asks.get(ref.askId).state).toBe("answered");

    t.db.query("DELETE FROM memos WHERE id = ?").run(id);
    t.asks.sweep();
    expect(() => t.asks.get(ref.askId)).toThrow();
  });

  it("makes the same turn when an answer is replayed later", () => {
    const hooks: Parameters<AskService["onReplyAnswer"]>[0][] = [];
    const created: Parameters<MemoService["createTextMemo"]>[0][] = [];
    const replyAsks = createReplyAsks({
      asks: {
        onReplyAnswer: (hook: Parameters<AskService["onReplyAnswer"]>[0]) => hooks.push(hook),
      } as unknown as AskService,
      store: {} as MemoStore,
    });
    replyAsks.answerWith({
      createTextMemo: (params) => {
        created.push(params);
        return {} as ReturnType<MemoService["createTextMemo"]>;
      },
    });
    const ask = sampleAsk({ id: "ask-1", link: { memoId: "m", threadId: "t" } });
    const answer = { ask, option: { id: "yes", label: "Ja" }, text: null, device: "macbook" };
    hooks[0]?.(answer);
    hooks[0]?.(answer);
    expect(created).toHaveLength(2);
    expect(created[0]).toEqual(created[1]);
    expect(created[0]?.startedAt).toBe(ask.createdAt);
  });
});

describe("the ask of a reply is a plain ask elsewhere", () => {
  it("lists with the others and names its memo and conversation on the wire", async () => {
    const t = setup();
    const id = await t.turn({ text: "Ist der Release fertig?" });
    t.asks.create({ caller: "builder", key: "k", input: { from: "builder", ...ASK } });
    const list = (await (await call(t.app, { path: "/v1/asks", headers: PHONE })).json()) as {
      items: Json[];
    };
    expect(list.items.map((a) => [a["origin"], a["memoId"]])).toEqual([
      ["reply", id],
      ["api", undefined],
    ]);
  });
});
