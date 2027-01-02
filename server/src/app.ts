import { createHealth, type Health } from "basalt-server/lifecycle";
import type { NamedToken } from "basalt-server/tokens";
import { requestSpan } from "basalt-server/elysia";
import { Elysia } from "elysia";
import { autoHead } from "elysia/auto-head";
import type { AskService } from "./ask/service.js";
import type { CallService } from "./call/service.js";
import type { Images } from "./media/images.js";
import type { PinService } from "./pin/service.js";
import type { PostService } from "./post/service.js";
import type { MemoMedia } from "./memo/media.js";
import type { ModelCatalog, Presets } from "./memo/presets.js";
import type { ReplyProgress } from "./memo/progress.js";
import type { MemoService } from "./memo/service.js";
import { artifactRoutes } from "./http/artifacts.js";
import { askRoutes } from "./http/asks.js";
import { callRoutes } from "./http/calls.js";
import { deviceAuth, requestDevice } from "./http/auth.js";
import { deviceRoutes } from "./http/devices.js";
import { pinRoutes } from "./http/pins.js";
import { postRoutes } from "./http/posts.js";
import { presetRoutes } from "./http/presets.js";
import { httpErrors } from "./http/errors.js";
import { eventRoutes } from "./http/events.js";
import { mediaRoutes } from "./http/media.js";
import { memoRoutes } from "./http/memos.js";
import { notifyRoutes } from "./http/notify.js";
import { threadRoutes } from "./http/threads.js";
import { uploadRoutes } from "./http/uploads.js";
import { Capabilities, HealthResponse, WhoamiResponse } from "./http/schemas.js";
import { statsRoutes } from "./http/stats.js";
import { telemetryRoutes } from "./http/telemetry.js";
import type { DeviceStore } from "./ports/devices.js";
import type { Notifier } from "./ports/notifier.js";
import type { MacPresence } from "./ports/presence.js";
import type { StatsStore } from "./ports/stats.js";
import type { TelemetryRelay } from "./telemetry/relay.js";

export interface AppDeps {
  deviceTokens: NamedToken[];
  memos: MemoService;
  /** Unset routes answer 503 `unavailable`; their subsystem is then listed in `degraded`. */
  devices?: DeviceStore | undefined;
  media?: MemoMedia | undefined;
  /** Unset: `PUT /v1/devices/presence` answers 503. */
  presence?: MacPresence | undefined;
  /** Unset: `POST /v1/notify` answers 503. */
  notifier?: Notifier | undefined;
  telemetry?: TelemetryRelay | undefined;
  stats?: StatsStore | undefined;
  /** Unset: `/v1/asks` answers 503 and the event stream carries no `ask.updated`. */
  asks?: AskService | undefined;
  /** Unset: `/v1/pins` answers 503 and the event stream carries no `pin.updated`. */
  pins?: PinService | undefined;
  /** Unset: `/v1/posts` and `/v1/threads/:id/read` answer 503 and the event stream carries no `thread.updated`. */
  posts?: PostService | undefined;
  /** Unset: `/v1/calls` answers 503 and the event stream carries no `call.updated`. */
  calls?: CallService | undefined;
  /** `IRIS_CALLS` is `on`; unset, no call is offered and `POST /v1/calls` is 503. */
  callsOn?: boolean | undefined;
  /** The Console's address as an app reaches it (`GET /v1/capabilities`). */
  factoryConsoleUrl?: string | undefined;
  /** The factory's chats are registered, so a memo may name one as its receiver. */
  factoryChats?: boolean | undefined;
  /** Uploaded images: unset, `POST /v1/uploads` answers 503 and `iris-image:` references are served as they are. */
  images?: Images | undefined;
  /** The model presets (`IRIS_MODEL_PRESETS`); unset, `GET /v1/presets` lists none. */
  presets?: Presets | undefined;
  /** The models a preset may be given (the destination's); unset, the list cannot be replaced. */
  presetModels?: (() => Promise<ModelCatalog>) | undefined;
  /** Names of optional subsystems that are not configured; surfaced on /health. */
  degraded?: string[];
  /** The lifecycle's health (its version and drain state); unset is a build of unknown version. */
  health?: Health | undefined;
  /** Memos with a step running or a take in progress (see `createBusyCount`); surfaced on /health so the restart gates can wait for idle. */
  inflight?: () => number;
  /** Text and tool progress of a running `act`: `memo.delta` / `memo.activity` events and `partialReply` on the detail. */
  progress?: ReplyProgress | undefined;
  /** Aborted by the drain: open event streams end, so the listener can close. */
  closing?: AbortSignal | undefined;
  /** SSE keepalive comment interval; tests shrink it. */
  sseKeepaliveMs?: number | undefined;
}

/** Composition root: wires adapters into ports and mounts routes. Nothing else. */
export function createApp(deps: AppDeps) {
  const degraded = deps.degraded ?? [];
  const health = deps.health ?? createHealth(undefined);
  for (const name of degraded) health.setReason(name, name);
  const auth = deviceAuth(deps.deviceTokens);
  const { memos, stats, devices, media, telemetry, notifier, asks, pins, images, presets } = deps;
  const { posts, calls } = deps;
  const callsOn = deps.callsOn === true;
  return new Elysia()
    .use(requestSpan({ ignorePaths: ["/health"] }))
    .use(httpErrors((request) => requestDevice(deps.deviceTokens, request) !== null))
    .use(autoHead())
    .get("/health", { response: { 200: HealthResponse, 503: HealthResponse } }, ({ set }) => {
      // The lifecycle body (status, version, reasons; 503 once draining) plus what the deploy gates and apps read.
      const { status, version, reasons } = health.report();
      if (status === "draining") set.status = 503;
      const body = { status, version, reasons: [...reasons], degraded };
      return { ...body, inflight: deps.inflight?.() ?? 0 };
    })
    .group("/v1", (v1) =>
      v1
        .use(auth)
        .get("/whoami", { response: WhoamiResponse }, ({ device }) => ({ device }))
        .get("/capabilities", { response: Capabilities }, () => ({
          calls: callsOn && calls?.connectable === true,
          ...(deps.factoryConsoleUrl && { factory: deps.factoryConsoleUrl }),
          ...(deps.factoryChats && { chats: true as const }),
        }))
        .use(memoRoutes({ memos, auth, progress: deps.progress, images, closing: deps.closing }))
        .use(presetRoutes({ presets, models: deps.presetModels, auth }))
        .use(threadRoutes({ memos, posts, auth }))
        .use(postRoutes({ posts, auth }))
        .use(callRoutes({ calls, callsOn, auth }))
        .use(artifactRoutes({ memos, auth }))
        .use(deviceRoutes({ devices, memos, presence: deps.presence, auth }))
        .use(notifyRoutes({ notifier, auth }))
        .use(telemetryRoutes({ telemetry, auth }))
        .use(mediaRoutes({ media, auth }))
        .use(statsRoutes({ stats, auth }))
        .use(askRoutes({ asks, images, auth, closing: deps.closing }))
        .use(pinRoutes({ pins, images, auth }))
        .use(uploadRoutes({ images, auth }))
        .use(
          eventRoutes({
            memos,
            asks,
            pins,
            posts,
            calls,
            auth,
            progress: deps.progress,
            closing: deps.closing,
            keepaliveMs: deps.sseKeepaliveMs,
          }),
        ),
    );
}
