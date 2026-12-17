import { describe, expect, it } from "bun:test";
import { createSqliteTopicStore } from "../adapters/sqlite-topics.js";
import { fakeNotifier, fakeSummarizer } from "../ports/fakes.js";
import type { Memo } from "../memo/memo.js";
import type { MemoStore } from "../memo/store.js";
import { fakeAudio, seedMemo, testStore } from "../memo/test-support.js";
import { createTopicService } from "../topic/service.js";
import { createStepHandlers } from "./steps.js";

function read(store: MemoStore, id: string): Memo {
  const memo = store.getMemo(id);
  if (!memo) throw new Error(`memo ${id} is gone`);
  return memo;
}

function setup(options: { topic?: string; topics?: boolean } = {}) {
  const { store, db, clock } = testStore();
  const topics = createTopicService({ store: createSqliteTopicStore({ db }), clock });
  const summarizer = fakeSummarizer({
    result: options.topic === undefined ? {} : { topic: options.topic },
  });
  const handlers = createStepHandlers({
    store,
    audio: fakeAudio(),
    summarizer,
    notifier: fakeNotifier(),
    ...(options.topics !== false && { topics }),
  });
  /** A first turn that has its transcript and reply, ready to be summarized. */
  const turn = (thread?: string) => {
    const memo = seedMemo(store, "transcribed");
    store.completeStep({
      id: memo.id,
      step: "transcribe",
      from: "transcribed",
      to: "transcribed",
      patch: { transcript: "we should book the hotel in Lisbon" },
    });
    store.markStepStarted({ id: memo.id, step: "act" });
    store.completeStep({
      id: memo.id,
      step: "act",
      from: "transcribed",
      to: "acted",
      patch: {
        replyText: "Booked.",
        thread: { id: thread ?? memo.id, kind: "hermes", title: "chat" },
      },
    });
    return read(store, memo.id);
  };
  return { store, topics, summarizer, handlers, turn };
}

describe("summarize with topics", () => {
  it("adds the topic names to the call and files nothing by itself", async () => {
    const { store, topics, summarizer, handlers, turn } = setup({ topic: "lisbon trip" });
    topics.create({ name: "Lisbon trip" });
    topics.create({ name: "House" });
    const memo = turn();
    await handlers.summarize?.({ memo });
    expect(summarizer.calls[0]?.topics).toEqual(["Lisbon trip", "House"]);
    const after = read(store, memo.id);
    expect(after.suggestedTopicId).toBe(topics.list()[0]?.id ?? null);
    expect(after.topicId).toBeNull();
  });

  it("adds nothing to the call while there are no topics", async () => {
    const { store, summarizer, handlers, turn } = setup({ topic: "Lisbon trip" });
    const memo = turn();
    await handlers.summarize?.({ memo });
    expect(summarizer.calls[0]).not.toHaveProperty("topics");
    expect(store.getMemo(memo.id)?.suggestedTopicId).toBeNull();
  });

  it("never takes a name that is not an existing topic", async () => {
    const { store, topics, handlers, turn } = setup({ topic: "Berlin" });
    topics.create({ name: "Lisbon trip" });
    const memo = turn();
    await handlers.summarize?.({ memo });
    expect(store.getMemo(memo.id)?.suggestedTopicId).toBeNull();
  });

  it("answers nothing when the host names none", async () => {
    const { store, topics, handlers, turn } = setup();
    topics.create({ name: "Lisbon trip" });
    const memo = turn();
    await handlers.summarize?.({ memo });
    expect(store.getMemo(memo.id)?.suggestedTopicId).toBeNull();
  });

  it("does not come back once the suggestion was turned down, even on a re-run", async () => {
    const { store, topics, summarizer, handlers, turn } = setup({ topic: "Lisbon trip" });
    const trip = topics.create({ name: "Lisbon trip" });
    const memo = turn();
    await handlers.summarize?.({ memo });
    expect(store.getMemo(memo.id)?.suggestedTopicId).toBe(trip.id);
    topics.remove({ topicId: trip.id, memoId: memo.id });
    expect(store.getMemo(memo.id)?.suggestedTopicId).toBeNull();

    summarizer.calls.length = 0;
    await handlers.summarize?.({ memo: read(store, memo.id) });
    expect(summarizer.calls[0]).not.toHaveProperty("topics");
    expect(store.getMemo(memo.id)?.suggestedTopicId).toBeNull();
  });

  it("offers the names only to the first turn of a conversation", async () => {
    const { store, topics, summarizer, handlers, turn } = setup({ topic: "Lisbon trip" });
    topics.create({ name: "Lisbon trip" });
    const first = turn();
    const second = turn(first.id);
    expect(store.getMemo(second.id)?.threadId).toBe(first.id);
    await handlers.summarize?.({ memo: second });
    expect(summarizer.calls[0]).not.toHaveProperty("topics");
    expect(store.getMemo(first.id)?.suggestedTopicId).toBeNull();
  });

  it("offers nothing to a conversation that is filed already, or has a suggestion", async () => {
    const { topics, summarizer, handlers, turn } = setup({ topic: "Lisbon trip" });
    const trip = topics.create({ name: "Lisbon trip" });
    const filed = turn();
    topics.file({ topicId: trip.id, memoId: filed.id });
    await handlers.summarize?.({ memo: filed });
    const suggested = turn();
    topics.suggest({ memoId: suggested.id, name: "Lisbon trip" });
    await handlers.summarize?.({ memo: suggested });
    expect(summarizer.calls.map((call) => call.topics)).toEqual([undefined, undefined]);
  });

  it("offers nothing to a transcription, which has no reply", async () => {
    const { store, topics, summarizer, handlers } = setup({ topic: "Lisbon trip" });
    topics.create({ name: "Lisbon trip" });
    const memo = seedMemo(store, "transcribed");
    store.completeStep({
      id: memo.id,
      step: "transcribe",
      from: "transcribed",
      to: "transcribed",
      patch: { transcript: "a dictation" },
    });
    const dictated = { ...read(store, memo.id), mode: "transcribe" as const };
    await handlers.summarize?.({ memo: dictated });
    expect(summarizer.calls[0]).not.toHaveProperty("topics");
  });

  it("runs without a topic service as before", async () => {
    const { summarizer, handlers, turn } = setup({ topics: false, topic: "x" });
    await handlers.summarize?.({ memo: turn() });
    expect(summarizer.calls[0]).not.toHaveProperty("topics");
  });
});
