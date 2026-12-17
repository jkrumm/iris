import { MemoError } from "../memo/errors.js";
import type { Clock } from "../ports/clock.js";
import { log } from "../telemetry/log.js";
import {
  DEFAULT_EMOJI,
  MAX_TOPICS,
  nameKey,
  normalizeEmoji,
  normalizeName,
  type Topic,
  type TopicView,
} from "./topic.js";
import type { TopicStore } from "./store.js";

export interface TopicInput {
  name?: string | undefined;
  emoji?: string | undefined;
  order?: number | undefined;
}

export interface TopicService {
  list(): TopicView[];
  /** 400 for a bad name or emoji, 409 for a name another topic has (case-insensitive) and for a 41st topic. */
  create(input: TopicInput & { name: string }): TopicView;
  /** Only the given fields change; the same refusals as `create`. */
  update(id: string, input: TopicInput): TopicView;
  /** Frees its conversations, deletes none. */
  delete(id: string): void;
  /** 404 `not_found` when there is no such topic. */
  assertExists(id: string): void;
  /** Files the memo's whole conversation; 404 for an unknown topic, memo or a deleted memo. */
  file(params: { topicId: string; memoId: string }): void;
  /** Takes the conversation out of the topic, or turns down a pending suggestion of it; repeatable. 404 as `file`. */
  remove(params: { topicId: string; memoId: string }): void;
  /** The topics a first turn's summary call may name, none when the memo may not be suggested one (`TopicStore.suggestable`) or no topic exists. */
  choices(memoId: string): Topic[];
  /** Suggests the topic whose name is `name` (case-insensitive, exact), if the memo may still be suggested one; a name no topic has is nothing. */
  suggest(params: { memoId: string; name: string }): boolean;
}

export function createTopicService(deps: {
  store: TopicStore;
  clock: Clock;
  newId?: (() => string) | undefined;
  limit?: number | undefined;
}): TopicService {
  const { store, clock, newId = () => crypto.randomUUID(), limit = MAX_TOPICS } = deps;
  const now = () => clock.now().toISOString();

  const mustGet = (id: string): Topic => {
    const topic = store.get(id);
    if (!topic) throw new MemoError("not_found", `topic ${id} not found`);
    return topic;
  };

  const view = (id: string): TopicView => {
    const found = store.list().find((topic) => topic.id === id);
    if (!found) throw new MemoError("not_found", `topic ${id} not found`);
    return found;
  };

  const assertNameFree = (name: string, exceptId?: string) => {
    const taken = store
      .list()
      .some((topic) => topic.id !== exceptId && nameKey(topic.name) === nameKey(name));
    if (taken) throw new MemoError("conflict", "another topic has this name");
  };

  return {
    list: () => store.list(),

    create({ name, emoji, order }) {
      const clean = normalizeName(name);
      const icon = emoji === undefined ? DEFAULT_EMOJI : normalizeEmoji(emoji);
      if (store.list().length >= limit) {
        throw new MemoError("conflict", `at most ${limit} topics`);
      }
      assertNameFree(clean);
      const at = now();
      const topic: Topic = {
        id: newId(),
        name: clean,
        emoji: icon,
        order: order ?? store.nextOrder(),
        createdAt: at,
        updatedAt: at,
      };
      store.insert(topic);
      log("topic.created", { topic_id: topic.id });
      return view(topic.id);
    },

    update(id, { name, emoji, order }) {
      const current = mustGet(id);
      const clean = name === undefined ? current.name : normalizeName(name);
      if (name !== undefined) assertNameFree(clean, id);
      store.update({
        ...current,
        name: clean,
        emoji: emoji === undefined ? current.emoji : normalizeEmoji(emoji),
        order: order ?? current.order,
        updatedAt: now(),
      });
      return view(id);
    },

    delete(id) {
      if (!store.delete({ id, at: now() })) {
        throw new MemoError("not_found", `topic ${id} not found`);
      }
      log("topic.deleted", { topic_id: id });
    },

    assertExists(id) {
      mustGet(id);
    },

    file({ topicId, memoId }) {
      mustGet(topicId);
      if (!store.file({ memoId, topicId, at: now() })) {
        throw new MemoError("not_found", `memo ${memoId} not found`);
      }
      log("topic.filed", { topic_id: topicId, memo_id: memoId });
    },

    remove({ topicId, memoId }) {
      mustGet(topicId);
      const outcome = store.remove({ memoId, topicId, at: now() });
      if (outcome === null) throw new MemoError("not_found", `memo ${memoId} not found`);
      if (outcome !== "none") log(`topic.${outcome}`, { topic_id: topicId, memo_id: memoId });
    },

    choices(memoId) {
      return store.suggestable(memoId) ? store.list() : [];
    },

    suggest({ memoId, name }) {
      const wanted = nameKey(name.replace(/\s+/g, " ").trim());
      const topic = store.list().find((candidate) => nameKey(candidate.name) === wanted);
      if (!topic || !store.suggest({ memoId, topicId: topic.id })) return false;
      log("topic.suggested", { topic_id: topic.id, memo_id: memoId });
      return true;
    },
  };
}
