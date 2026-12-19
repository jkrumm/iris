import { Elysia } from "elysia";
import { configured } from "../memo/errors.js";
import type { MemoService } from "../memo/service.js";
import type { PostService } from "../post/service.js";
import type { deviceAuth } from "./auth.js";
import {
  ErrorBody,
  Thread,
  ThreadDetail,
  ThreadIdParams,
  ThreadList,
  ThreadListQuery,
} from "./schemas.js";
import { threadDetailJson, threadJson } from "./serialize.js";

/** `/threads/*`: Iris's own record of a conversation; Hermes is not consulted. */
export function threadRoutes(deps: {
  memos: MemoService;
  /** Unset: `POST /threads/:id/read` answers 503. */
  posts?: PostService | undefined;
  auth: ReturnType<typeof deviceAuth>;
}) {
  const { memos, auth } = deps;

  return new Elysia({ prefix: "/threads" })
    .use(auth)
    .get(
      "/",
      { query: ThreadListQuery, response: { 200: ThreadList, 400: ErrorBody } },
      ({ query }) => {
        const { threads, nextCursor } = memos.listThreads({
          ...(query.limit !== undefined && { limit: query.limit }),
          cursor: query.cursor,
        });
        return { items: threads.map(threadJson), nextCursor };
      },
    )
    .get(
      "/:id",
      {
        params: ThreadIdParams,
        response: { 200: ThreadDetail, 404: ErrorBody },
      },
      ({ params }) => threadDetailJson(memos.getThread(params.id)),
    )
    .post(
      "/:id/read",
      {
        params: ThreadIdParams,
        response: { 200: Thread, 404: ErrorBody, 503: ErrorBody },
      },
      // The mark is shared: every device reads the conversation as read.
      ({ params }) => threadJson(configured(deps.posts, "posts").markRead(params.id)),
    );
}
