import { Elysia } from "elysia";
import { configured } from "../memo/errors.js";
import type { TopicService } from "../topic/service.js";
import type { deviceAuth } from "./auth.js";
import { strictJson } from "./request.js";
import {
  CreateTopicBody,
  ErrorBody,
  Topic,
  TopicIdParams,
  TopicItemParams,
  TopicList,
  UpdateTopicBody,
} from "./schemas.js";
import { topicJson } from "./serialize.js";

/**
 * `/topics/*`: named folders for conversations. A conversation (a thread, or a memo with none) is in at most one topic; the item routes
 * take any memo of it and act on the whole thread. Every token is trusted equally, topics are shared across devices.
 */
export function topicRoutes(deps: {
  topics: TopicService | undefined;
  auth: ReturnType<typeof deviceAuth>;
}) {
  const { auth } = deps;
  const topics = () => configured(deps.topics, "topics");

  return new Elysia({ prefix: "/topics" })
    .use(auth)
    .get("/", { response: { 200: TopicList, 503: ErrorBody } }, () => ({
      items: topics().list().map(topicJson),
    }))
    .post(
      "/",
      {
        body: CreateTopicBody,
        response: { 201: Topic, 400: ErrorBody, 409: ErrorBody, 503: ErrorBody },
      },
      ({ body, set }) => {
        set.status = 201;
        return topicJson(topics().create(body));
      },
    )
    .patch(
      "/:id",
      {
        parse: strictJson(["name", "emoji", "order"]),
        params: TopicIdParams,
        body: UpdateTopicBody,
        response: { 200: Topic, 400: ErrorBody, 404: ErrorBody, 409: ErrorBody, 503: ErrorBody },
      },
      ({ params, body }) => topicJson(topics().update(params.id, body)),
    )
    .delete(
      "/:id",
      { params: TopicIdParams, response: { 404: ErrorBody, 503: ErrorBody } },
      ({ params, set }) => {
        topics().delete(params.id);
        set.status = 204;
      },
    )
    .put(
      "/:id/items/:memoId",
      { params: TopicItemParams, response: { 404: ErrorBody, 503: ErrorBody } },
      ({ params, set }) => {
        topics().file({ topicId: params.id, memoId: params.memoId });
        set.status = 204;
      },
    )
    .delete(
      "/:id/items/:memoId",
      { params: TopicItemParams, response: { 404: ErrorBody, 503: ErrorBody } },
      ({ params, set }) => {
        topics().remove({ topicId: params.id, memoId: params.memoId });
        set.status = 204;
      },
    );
}
