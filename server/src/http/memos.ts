import { Elysia } from "elysia";
import { configured, MemoError } from "../memo/errors.js";
import type { Images } from "../media/images.js";
import type { MemoImage } from "../memo/memo.js";
import { log } from "../telemetry/log.js";
import type { ReplyProgress } from "../memo/progress.js";
import type { MemoService } from "../memo/service.js";
import type { deviceAuth } from "./auth.js";
import { readBoundedBytes } from "./read-bounded.js";
import { clampWait, strictJson, untilDrained } from "./request.js";
import {
  CompleteBody,
  CreateMemoBody,
  CreateTextMemoBody,
  ErrorBody,
  FlagsBody,
  ListQuery,
  MemoDetail,
  MemoIdParams,
  MemoList,
  Memo,
  ResultQuery,
  RetryBody,
  ScopeQuery,
  SegmentParams,
  TooLargeError,
  UnprocessableError,
} from "./schemas.js";
import { collapsedMemoJson, detailJson, memoJson } from "./serialize.js";

const SEGMENT_TYPES = new Set(["audio/mp4", "application/octet-stream"]);

/** `/memos/*`. Takes the guard instance so handlers see the resolved `device`. */
export function memoRoutes(deps: {
  memos: MemoService;
  auth: ReturnType<typeof deviceAuth>;
  progress?: ReplyProgress | undefined;
  /** Resolves the `images` of a request; unset, a request with pictures is 503. */
  images?: Images | undefined;
  /** Aborted by the server's drain: an open `/result` poll answers 202. */
  closing?: AbortSignal | undefined;
}) {
  const { memos, auth, progress, images } = deps;

  /** The pictures a request names, stored as the memo's: none for none, 422 for a reference no upload answers for, 413 for too many bytes. */
  const attached = async (refs: readonly string[] | undefined): Promise<MemoImage[]> => {
    if (!refs || refs.length === 0) return [];
    const found = await configured(images, "uploads").attach(refs);
    log("memo.images_attached", {
      count: found.length,
      bytes: found.reduce((sum, image) => sum + image.bytes, 0),
    });
    return found.map(({ id, width, height }) => ({ id, width, height }));
  };

  return new Elysia({ prefix: "/memos" })
    .use(auth)
    .post(
      "/",
      {
        body: CreateMemoBody,
        response: {
          200: Memo,
          201: Memo,
          400: ErrorBody,
          404: ErrorBody,
          409: ErrorBody,
          503: ErrorBody,
        },
      },
      ({ body, device, set }) => {
        const { memo, created } = memos.createMemo({
          id: body.id,
          mode: body.mode,
          device,
          startedAt: body.startedAt,
          threadId: body.threadId,
          preset: body.preset,
          to: body.to,
        });
        set.status = created ? 201 : 200;
        return memoJson(memo);
      },
    )
    .post(
      "/text",
      {
        body: CreateTextMemoBody,
        response: {
          202: Memo,
          400: ErrorBody,
          404: ErrorBody,
          409: ErrorBody,
          413: TooLargeError,
          422: UnprocessableError,
          503: ErrorBody,
        },
      },
      async ({ body, device, set }) => {
        const { memo } = memos.createTextMemo({
          id: body.id,
          mode: body.mode,
          device,
          startedAt: body.startedAt,
          text: body.text,
          threadId: body.threadId,
          preset: body.preset,
          images: await attached(body.images),
          language: body.language,
          to: body.to,
        });
        set.status = 202;
        return memoJson(memo);
      },
    )
    .put(
      "/:id/segments/:n",
      {
        // Raw bytes: no JSON/form parser may touch the body, the handler streams it itself.
        parse: "none",
        params: SegmentParams,
        response: { 400: ErrorBody, 404: ErrorBody, 409: ErrorBody, 413: TooLargeError },
      },
      async ({ params, request, set }) => {
        const type = request.headers.get("content-type")?.split(";")[0]?.trim().toLowerCase();
        if (type && !SEGMENT_TYPES.has(type)) {
          throw new MemoError("bad_request", "content-type must be audio/mp4 or octet-stream");
        }
        const bytes = await readBoundedBytes(request, memos.maxSegmentBytes, "segment");
        await memos.putSegment({ id: params.id, index: Number(params.n), bytes });
        set.status = 200;
      },
    )
    .post(
      "/:id/complete",
      {
        params: MemoIdParams,
        body: CompleteBody,
        response: {
          202: Memo,
          400: ErrorBody,
          404: ErrorBody,
          409: ErrorBody,
          413: TooLargeError,
          422: UnprocessableError,
          503: ErrorBody,
        },
      },
      async ({ params, body, set }) => {
        const memo = memos.complete({
          id: params.id,
          segmentCount: body.segmentCount,
          preset: body.preset,
          images: await attached(body.images),
          to: body.to,
        });
        set.status = 202;
        return memoJson(memo);
      },
    )
    .post(
      "/:id/retry",
      {
        params: MemoIdParams,
        body: RetryBody,
        response: { 202: Memo, 400: ErrorBody, 404: ErrorBody, 409: ErrorBody },
      },
      ({ params, body, set }) => {
        const memo = memos.retry({ id: params.id, from: body.from });
        set.status = 202;
        return memoJson(memo);
      },
    )
    .post(
      "/:id/stop",
      {
        params: MemoIdParams,
        response: { 202: Memo, 404: ErrorBody, 409: ErrorBody, 503: ErrorBody },
      },
      async ({ params, set }) => {
        const memo = await memos.stop(params.id);
        set.status = 202;
        return memoJson(memo);
      },
    )
    .get("/", { query: ListQuery, response: { 200: MemoList, 400: ErrorBody } }, ({ query }) => {
      const {
        memos: items,
        nextCursor,
        conversations,
      } = memos.list({
        ...(query.limit !== undefined && { limit: query.limit }),
        cursor: query.cursor,
        q: query.q,
        state: query.state,
        favorite: query.favorite === "true" ? true : undefined,
        archived: query.archived === "true" ? true : undefined,
        kind: query.kind,
        thread: query.thread === "true" ? true : undefined,
        collapse: query.collapse === "thread" ? true : undefined,
        transcripts: query.transcripts,
      });
      return {
        items: items.map((memo) => collapsedMemoJson(memo, conversations.get(memo.id))),
        nextCursor,
      };
    })
    .get(
      "/:id",
      {
        params: MemoIdParams,
        response: { 200: MemoDetail, 404: ErrorBody },
      },
      ({ params }) => detailJson(memos.get(params.id), progress?.partial(params.id)),
    )
    .patch(
      "/:id",
      {
        parse: strictJson(["done", "favorite", "archived"]),
        params: MemoIdParams,
        query: ScopeQuery,
        body: FlagsBody,
        response: { 200: Memo, 400: ErrorBody, 404: ErrorBody, 409: ErrorBody },
      },
      ({ params, query, body }) =>
        memoJson(memos.setFlags({ id: params.id, thread: query.scope === "thread", ...body })),
    )
    .delete(
      "/:id",
      {
        params: MemoIdParams,
        query: ScopeQuery,
        response: { 200: Memo, 404: ErrorBody, 409: ErrorBody },
      },
      ({ params, query }) =>
        memoJson(memos.delete(params.id, { thread: query.scope === "thread" })),
    )
    .post(
      "/:id/restore",
      {
        params: MemoIdParams,
        query: ScopeQuery,
        response: { 200: Memo, 404: ErrorBody, 409: ErrorBody },
      },
      ({ params, query }) =>
        memoJson(memos.restore(params.id, { thread: query.scope === "thread" })),
    )
    .get(
      "/:id/result",
      {
        params: MemoIdParams,
        query: ResultQuery,
        response: { 200: Memo, 202: Memo, 404: ErrorBody },
      },
      async ({ params, query, request, server, set }) => {
        // Bun's idle timeout would cut a long poll; the wait timer bounds it instead.
        server?.timeout(request, 0);
        const { memo, ready } = await untilDrained(
          { request: request.signal, closing: deps.closing },
          (signal) =>
            memos.waitForResult({ id: params.id, waitSeconds: clampWait(query.wait), signal }),
        );
        set.status = ready ? 200 : 202;
        return memoJson(memo);
      },
    );
}
