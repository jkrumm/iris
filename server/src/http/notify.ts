import { Elysia } from "elysia";
import { configured } from "../memo/errors.js";
import type { Notifier } from "../ports/notifier.js";
import { log } from "../telemetry/log.js";
import type { deviceAuth } from "./auth.js";
import { ErrorBody, NotifyBody, NotifyResponse } from "./schemas.js";

/**
 * `POST /notify`: pushes a banner that belongs to no memo (a session ended, a job result) to every device with an APNs token. Called by
 * agents with their own entry in `IRIS_DEVICE_TOKENS`; every token is trusted equally. Title and body are never logged.
 */
export function notifyRoutes(deps: {
  notifier: Notifier | undefined;
  auth: ReturnType<typeof deviceAuth>;
}) {
  const { notifier, auth } = deps;

  return new Elysia()
    .use(auth)
    .post(
      "/notify",
      { body: NotifyBody, response: { 200: NotifyResponse, 400: ErrorBody, 503: ErrorBody } },
      async ({ body, device }) => {
        const { delivered } = await configured(notifier, "notifier").announce({
          title: body.title,
          body: body.body,
          ...(body.key !== undefined && { key: body.key }),
        });
        log("notify.notice_request", { device, delivered });
        return { delivered };
      },
    );
}
