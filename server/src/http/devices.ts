import { Elysia } from "elysia";
import { configured, MemoError } from "../memo/errors.js";
import type { MemoService } from "../memo/service.js";
import type { DeviceStore } from "../ports/devices.js";
import type { MacPresence } from "../ports/presence.js";
import type { deviceAuth } from "./auth.js";
import {
  ActivityTokenBody,
  Device,
  ErrorBody,
  MemoIdParams,
  PresenceBody,
  RegisterDeviceBody,
} from "./schemas.js";
import { deviceJson } from "./serialize.js";

/**
 * `POST /devices/register`, `PUT /devices/presence` and `PUT /memos/:id/activity-token`. Identity is always the
 * authenticated device, never a body field.
 */
export function deviceRoutes(deps: {
  devices: DeviceStore | undefined;
  memos: MemoService;
  presence?: MacPresence | undefined;
  auth: ReturnType<typeof deviceAuth>;
}) {
  const { devices, memos, presence, auth } = deps;

  return new Elysia()
    .use(auth)
    .post(
      "/devices/register",
      {
        body: RegisterDeviceBody,
        response: { 200: Device, 400: ErrorBody, 503: ErrorBody },
      },
      ({ body, device }) =>
        deviceJson(
          configured(devices, "devices").registerDevice({
            device,
            name: body.name,
            platform: body.platform,
            apnsToken: body.apnsToken,
            apnsEnv: body.apnsEnv,
            pushToStartToken: body.pushToStartToken,
          }),
        ),
    )
    .put(
      "/devices/presence",
      { body: PresenceBody, response: { 400: ErrorBody, 503: ErrorBody } },
      ({ body, device, set }) => {
        const store = configured(devices, "devices");
        if (store.getDevice(device)?.platform !== "macos") {
          throw new MemoError(
            "bad_request",
            "only a registered macOS device reports presence (POST /v1/devices/register)",
          );
        }
        const activeUntil = body.activeUntil === null ? null : new Date(body.activeUntil);
        if (activeUntil !== null && Number.isNaN(activeUntil.getTime())) {
          throw new MemoError("bad_request", "activeUntil is not a date");
        }
        configured(presence, "presence").set({ device, activeUntil });
        set.status = 204;
      },
    )
    .put(
      "/memos/:id/activity-token",
      {
        params: MemoIdParams,
        body: ActivityTokenBody,
        response: { 400: ErrorBody, 404: ErrorBody, 503: ErrorBody },
      },
      ({ params, body, set }) => {
        const store = configured(devices, "devices");
        memos.get(params.id); // 404 for an unknown memo
        store.setActivityToken({ memoId: params.id, token: body.token });
        set.status = 204;
      },
    );
}
