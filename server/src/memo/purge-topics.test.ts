import { describe, expect, it } from "bun:test";
import { createSqliteTopicStore } from "../adapters/sqlite-topics.js";
import { fakeAssetStore, fakeSpeechCache } from "../ports/fakes.js";
import { createTopicService } from "../topic/service.js";
import { createAudioRetention } from "./audio-retention.js";
import { createPurger } from "./purge.js";
import { fakeAudio, seedMemo, testStore, transition } from "./test-support.js";

const DAY = 24 * 60 * 60 * 1000;

function setup() {
  const { store, db, clock } = testStore();
  clock.advance(100 * DAY);
  const audio = fakeAudio();
  const purger = createPurger({
    store,
    audio,
    speechCache: fakeSpeechCache(),
    assets: fakeAssetStore(),
    retention: createAudioRetention({ store, audio, clock }),
    clock,
  });
  const topics = createTopicService({ store: createSqliteTopicStore({ db }), clock });
  /** A notified conversation of `turns` memos, the last created `days` ago and each turn a day before the next. */
  const conversation = (days: number, turns = 1) => {
    const ids: string[] = [];
    let thread: string | undefined;
    for (let turn = 0; turn < turns; turn++) {
      const { id } = seedMemo(store, "transcribed");
      thread ??= id;
      store.markStepStarted({ id, step: "act" });
      store.completeStep({
        id,
        step: "act",
        from: "transcribed",
        to: "acted",
        patch: { thread: { id: thread, kind: "hermes", title: "chat" } },
      });
      transition(store, { id, from: "acted", to: "notified" });
      const age = (days + (turns - 1 - turn)) * DAY;
      db.query("UPDATE memos SET created_at = ? WHERE id = ?").run(
        new Date(clock.now().getTime() - age).toISOString(),
        id,
      );
      ids.push(id);
    }
    return ids;
  };
  const alive = (ids: string[]) => ids.filter((id) => store.getMemo(id) !== null);
  return { store, db, clock, purger, topics, conversation, alive };
}

describe("retention and topics", () => {
  it("keeps a filed conversation however old it is, like a favourite", async () => {
    const { purger, topics, conversation, alive } = setup();
    const topic = topics.create({ name: "Trip" });
    const filed = conversation(90, 2);
    const loose = conversation(90);
    topics.file({ topicId: topic.id, memoId: filed[1] as string });
    expect(await purger.sweep()).toEqual(loose);
    expect(alive(filed)).toEqual(filed);
    expect(alive(loose)).toEqual([]);
  });

  it("keeps the whole thread when only one of its memos is filed", async () => {
    const { db, purger, topics, conversation, alive } = setup();
    const topic = topics.create({ name: "Trip" });
    const ids = conversation(60, 2);
    topics.file({ topicId: topic.id, memoId: ids[0] as string });
    // A memo the topic columns missed (a thread that grew in some other way) is still protected by its filed sibling.
    db.query("UPDATE memos SET topic_id = NULL WHERE id = ?").run(ids[1] as string);
    await purger.sweep();
    expect(alive(ids)).toEqual(ids);
  });

  it("counts from the last memo again once taken out, but gives at least 7 days", async () => {
    const { clock, purger, topics, conversation, alive } = setup();
    const topic = topics.create({ name: "Trip" });
    const old = conversation(90);
    const recent = conversation(25);
    for (const id of [...old, ...recent]) topics.file({ topicId: topic.id, memoId: id });
    for (const id of [...old, ...recent]) topics.remove({ topicId: topic.id, memoId: id });

    // Taken out now: the old one has a week, the recent one is 25 days old, so 5 days of the usual 30 are left, and the week is longer.
    clock.advance(6 * DAY);
    expect(await purger.sweep()).toEqual([]);
    clock.advance(DAY);
    expect((await purger.sweep()).toSorted()).toEqual([...old, ...recent].toSorted());
    expect(alive([...old, ...recent])).toEqual([]);
  });

  it("keeps the usual 30 days when they outlast the week", async () => {
    const { clock, purger, topics, conversation, alive } = setup();
    const topic = topics.create({ name: "Trip" });
    const fresh = conversation(2);
    topics.file({ topicId: topic.id, memoId: fresh[0] as string });
    topics.remove({ topicId: topic.id, memoId: fresh[0] as string });
    clock.advance(10 * DAY);
    await purger.sweep();
    expect(alive(fresh)).toEqual(fresh);
    clock.advance(19 * DAY);
    await purger.sweep();
    expect(alive(fresh)).toEqual([]);
  });

  it("gives the same week to the conversations of a deleted topic", async () => {
    const { clock, purger, topics, conversation, alive } = setup();
    const topic = topics.create({ name: "Trip" });
    const ids = conversation(90, 2);
    topics.file({ topicId: topic.id, memoId: ids[0] as string });
    clock.advance(40 * DAY);
    await purger.sweep();
    expect(alive(ids)).toEqual(ids);
    topics.delete(topic.id);
    clock.advance(6 * DAY);
    await purger.sweep();
    expect(alive(ids)).toEqual(ids);
    clock.advance(DAY);
    await purger.sweep();
    expect(alive(ids)).toEqual([]);
  });

  it("a conversation that is filed again is exempt again", async () => {
    const { clock, purger, topics, conversation, alive } = setup();
    const topic = topics.create({ name: "Trip" });
    const ids = conversation(90);
    topics.file({ topicId: topic.id, memoId: ids[0] as string });
    topics.remove({ topicId: topic.id, memoId: ids[0] as string });
    topics.file({ topicId: topic.id, memoId: ids[0] as string });
    clock.advance(30 * DAY);
    await purger.sweep();
    expect(alive(ids)).toEqual(ids);
  });
});
