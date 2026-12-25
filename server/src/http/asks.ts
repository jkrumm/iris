import { Elysia } from "elysia";
import type { AskService, CloseResult } from "../ask/service.js";
import type { Images } from "../media/images.js";
import { configured } from "../memo/errors.js";
import type { deviceAuth } from "./auth.js";
import { clampWait, strictJson, untilDrained } from "./request.js";
import {
  AnswerAskBody,
  Ask,
  AskClosedError,
  AskIdParams,
  AskList,
  AskListQuery,
  AskOutcomeBody,
  CreateAskBody,
  ErrorBody,
  ResultQuery,
} from "./schemas.js";
import { withInlinedAsk } from "./inline-images.js";
import { askJson } from "./serialize.js";

const CREATE_KEYS = [
  "key",
  "from",
  "question",
  "context",
  "attachment",
  "options",
  "text",
  "fallback",
  "expiresAt",
  "url",
];

/** The 409 body of an answer or withdraw that found the ask closed, with the ask as it stands. */
const closedBody = ({ result, ask }: CloseResult) => {
  if (result === "conflict") {
    return {
      error: "conflict" as const,
      message: `ask ${ask.id} is already answered`,
      ask: askJson(ask),
    };
  }
  return {
    error: "bad_state" as const,
    message: `ask ${ask.id} is ${ask.state}`,
    ask: askJson(ask),
  };
};

/**
 * `/asks/*`: a question any token may put to the owner, answered by an app device. Iris never calls the sender back: it reads
 * the answer by long-polling `GET /asks/:id?wait=` or by listing. Every token is trusted equally (only create is keyed to the caller);
 * the reads (list and get) carry the images of the context and a document attachment as `data:` URLs, a write answers with the references as sent;
 * the registered-device rule on answers guards against an agent answering itself by mistake, it is no security boundary.
 */
export function askRoutes(deps: {
  asks: AskService | undefined;
  images?: Images | undefined;
  auth: ReturnType<typeof deviceAuth>;
  /** Aborted by the server's drain: an open long poll answers with the ask as it stands. */
  closing?: AbortSignal | undefined;
}) {
  const { auth } = deps;
  const asks = () => configured(deps.asks, "asks");

  return new Elysia({ prefix: "/asks" })
    .use(auth)
    .post(
      "/",
      {
        parse: strictJson(CREATE_KEYS),
        body: CreateAskBody,
        response: { 200: Ask, 201: Ask, 400: ErrorBody, 409: ErrorBody, 503: ErrorBody },
      },
      ({ body, device, set }) => {
        const { key, ...input } = body;
        const { ask, created } = asks().create({ caller: device, key, input });
        set.status = created ? 201 : 200;
        return askJson(ask);
      },
    )
    .get(
      "/",
      { query: AskListQuery, response: { 200: AskList, 400: ErrorBody, 503: ErrorBody } },
      async ({ query }) => ({
        items: await Promise.all(
          asks()
            .list({ state: query.state })
            .map((ask) => withInlinedAsk(deps.images, askJson(ask))),
        ),
      }),
    )
    .get(
      "/:id",
      {
        params: AskIdParams,
        query: ResultQuery,
        response: { 200: Ask, 404: ErrorBody, 503: ErrorBody },
      },
      async ({ params, query, request, server }) => {
        // Bun's idle timeout would cut a long poll; the wait bounds it instead.
        server?.timeout(request, 0);
        const ask = await untilDrained(
          { request: request.signal, closing: deps.closing },
          (signal) => asks().wait({ id: params.id, waitSeconds: clampWait(query.wait), signal }),
        );
        return withInlinedAsk(deps.images, askJson(ask));
      },
    )
    .post(
      "/:id/answer",
      {
        parse: strictJson(["option", "text"]),
        params: AskIdParams,
        body: AnswerAskBody,
        response: {
          200: Ask,
          400: ErrorBody,
          403: ErrorBody,
          404: ErrorBody,
          409: AskClosedError,
          503: ErrorBody,
        },
      },
      ({ params, body, device, status }) => {
        const outcome = asks().answer({
          id: params.id,
          device,
          option: body.option,
          text: body.text,
        });
        if (outcome.result === "done" || outcome.result === "same") return askJson(outcome.ask);
        return status(409, closedBody(outcome));
      },
    )
    .delete(
      "/:id",
      {
        params: AskIdParams,
        response: { 200: Ask, 404: ErrorBody, 409: AskClosedError, 503: ErrorBody },
      },
      ({ params, device, status }) => {
        const outcome = asks().withdraw({ id: params.id, caller: device });
        if (outcome.result === "done" || outcome.result === "same") return askJson(outcome.ask);
        return status(409, closedBody(outcome));
      },
    )
    .post(
      "/:id/outcome",
      {
        parse: strictJson(["text", "tone"]),
        params: AskIdParams,
        body: AskOutcomeBody,
        response: { 200: Ask, 400: ErrorBody, 404: ErrorBody, 409: ErrorBody, 503: ErrorBody },
      },
      ({ params, body }) =>
        askJson(asks().setOutcome({ id: params.id, text: body.text, tone: body.tone })),
    );
}
