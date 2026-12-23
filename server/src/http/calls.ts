import { Elysia } from "elysia";
import type { CallService } from "../call/service.js";
import { configured, MemoError } from "../memo/errors.js";
import type { deviceAuth } from "./auth.js";
import { strictJson } from "./request.js";
import {
  CallDetail,
  Call,
  CallIdParams,
  ErrorBody,
  StartCallBody,
  StartedCall,
} from "./schemas.js";
import { callDetailJson, callJson, startedCallJson } from "./serialize.js";

const START_KEYS = ["offer", "transport", "conversationId", "language"];

/**
 * `/calls`: a live voice call. The server creates the session at the audio door, keeps its sideband for the call's life and hands the
 * voice model's tasks to Hermes; the call's speech and Hermes's turns are one conversation afterwards. One call at a time (409). Every
 * token is trusted equally: any device can read or end the call. Speech, tasks and replies are never logged.
 */
export function callRoutes(deps: {
  calls: CallService | undefined;
  /** Off: no call is started. A call already running can still be read and ended. */
  callsOn: boolean;
  auth: ReturnType<typeof deviceAuth>;
}) {
  const { auth } = deps;

  return new Elysia({ prefix: "/calls" })
    .use(auth)
    .post(
      "/",
      {
        parse: strictJson(START_KEYS),
        body: StartCallBody,
        response: {
          201: StartedCall,
          400: ErrorBody,
          404: ErrorBody,
          409: ErrorBody,
          503: ErrorBody,
        },
      },
      async ({ body, device, set }) => {
        if (!deps.callsOn) throw new MemoError("unavailable", "calls are switched off");
        const calls = configured(deps.calls, "calls");
        if ((body.offer === undefined) === (body.transport === undefined)) {
          throw new MemoError("bad_request", "send exactly one of offer and transport");
        }
        const started = await calls.start({
          device,
          offer: body.offer,
          websocket: body.transport !== undefined,
          conversationId: body.conversationId,
          language: body.language,
        });
        set.status = 201;
        return startedCallJson(started);
      },
    )
    .get(
      "/:id",
      {
        params: CallIdParams,
        response: { 200: CallDetail, 404: ErrorBody, 503: ErrorBody },
      },
      ({ params }) => callDetailJson(configured(deps.calls, "calls").get(params.id)),
    )
    .post(
      "/:id/end",
      {
        params: CallIdParams,
        response: { 200: Call, 404: ErrorBody, 503: ErrorBody },
      },
      async ({ params }) => callJson(await configured(deps.calls, "calls").end(params.id)),
    );
}
