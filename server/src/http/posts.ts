import { Elysia } from "elysia";
import { configured } from "../memo/errors.js";
import type { PostService } from "../post/service.js";
import type { deviceAuth } from "./auth.js";
import { strictJson } from "./request.js";
import { CreatePostBody, ErrorBody, Post, TooLargeError } from "./schemas.js";

const CREATE_KEYS = ["from", "title", "body", "conversation", "notify", "key", "replyTo", "chat"];

/**
 * `POST /posts`: a message any token may put into a conversation with the owner. It is read through the thread and memo routes
 * and answered like any turn of the conversation. Every token is trusted equally; idempotency and the standing conversation are
 * keyed to the caller. Title and body are never logged.
 */
export function postRoutes(deps: {
  posts: PostService | undefined;
  auth: ReturnType<typeof deviceAuth>;
}) {
  const { auth } = deps;

  return new Elysia().use(auth).post(
    "/posts",
    {
      parse: strictJson(CREATE_KEYS),
      body: CreatePostBody,
      response: {
        200: Post,
        201: Post,
        400: ErrorBody,
        404: ErrorBody,
        409: ErrorBody,
        413: TooLargeError,
        429: ErrorBody,
        503: ErrorBody,
      },
    },
    async ({ body, device, set }) => {
      const { key, ...input } = body;
      const { post, created } = await configured(deps.posts, "posts").create({
        caller: device,
        key,
        input,
      });
      set.status = created ? 201 : 200;
      return post;
    },
  );
}
