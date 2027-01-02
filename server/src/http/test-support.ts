import { createApp } from "../app.js";
import { createSqliteAskStore } from "../adapters/sqlite-asks.js";
import { createAskService, type AskService } from "../ask/service.js";
import { createSqlitePinStore } from "../adapters/sqlite-pins.js";
import { createPinService } from "../pin/service.js";
import { createSqlitePostStore } from "../adapters/sqlite-posts.js";
import { createSqliteCallStore } from "../adapters/sqlite-calls.js";
import { createCallService, type CallService, type CallTurns } from "../call/service.js";
import type { Agenda } from "../ports/agenda.js";
import { createPostService } from "../post/service.js";
import { createReplyAssets } from "../memo/reply-assets.js";
import { createMemoryPresence } from "../adapters/presence-memory.js";
import { createSqliteDeviceStore } from "../adapters/sqlite-devices.js";
import { createSqliteStatsStore } from "../adapters/sqlite-stats.js";
import { createMemoEvents, memoEvent, type MemoEvents } from "../memo/events.js";
import type { Summarizer } from "../ports/summarizer.js";
import type { Destination } from "../ports/destination.js";
import { createRunner, type StepHandlers } from "../memo/runner.js";
import { createMemoMedia } from "../memo/media.js";
import { createImages, type Images } from "../media/images.js";
import { documentReferrers } from "../media/referrers.js";
import { ffmpegImageNormalizer } from "../adapters/image-ffmpeg.js";
import { createReplyProgress, type ReplyProgress } from "../memo/progress.js";
import { createReplyAsks, type ReplyAsks } from "../memo/reply-asks.js";
import type { ModelCatalog, Presets } from "../memo/presets.js";
import { createMemoService } from "../memo/service.js";
import type { MemoStore } from "../memo/store.js";
import { fakeAudio, testStore } from "../memo/test-support.js";
import {
  fakeAssetStore,
  fakeDestination,
  fakeCombiner,
  fakeDiagramRenderer,
  fakeImageStore,
  fakeLiveDoor,
  type FakeLiveDoor,
  fakeNotifier,
  fakeSpeaker,
  fakeSpeechCache,
} from "../ports/fakes.js";
import type { Timer } from "../ports/clock.js";
import type { ImageNormalizer } from "../ports/images.js";
import { fakeOtlpExporter } from "../telemetry/fakes.js";
import { createTelemetryRelay } from "../telemetry/relay.js";
import { parseDeviceTokens } from "./auth.js";

export const PHONE_TOKEN = "tok-phone-0123456789abcdef0123456789";
export const MAC_TOKEN = "tok-mac-0123456789abcdef0123456789";
export const TOKENS = `${PHONE_TOKEN}=iphone,${MAC_TOKEN}=macbook`;
export const PHONE = { authorization: `Bearer ${PHONE_TOKEN}` };
export const MAC = { authorization: `Bearer ${MAC_TOKEN}` };

/** The whole server over in-memory SQLite, a fake audio store and a manual clock. */
export function testApp(
  options: {
    /** Step handlers, or a function of the test's store (for `createStepHandlers`). */
    handlers?:
      | StepHandlers
      | ((
          store: MemoStore,
          ctx: {
            asks: AskService;
            replyAsks: ReplyAsks;
            /** The calls' turns, for `createStepHandlers({ calls })`: read through, the service is built after the handlers. */
            callTurns: CallTurns;
          },
        ) => StepHandlers);
    maxSegmentBytes?: number;
    sseKeepaliveMs?: number;
    closing?: AbortSignal;
    /** The runner's backoff timer; default a real one. */
    sleep?: (ms: number) => Promise<void>;
    /** The progress bus; pass the one the handlers' `createStepHandlers` publishes to. Default a fresh one. */
    progress?: ReplyProgress;
    /** `false` leaves speech unconfigured (503). */
    speaker?: ReturnType<typeof fakeSpeaker> | false;
    combiner?: ReturnType<typeof fakeCombiner>;
    /** The reply asset files; pass the one the handlers' `createReplyAssets` writes to. */
    assets?: ReturnType<typeof fakeAssetStore>;
    /** The image re-encoder behind `POST /v1/uploads`; default real ffmpeg. */
    imageNormalizer?: ImageNormalizer;
    /** `false` leaves uploads unconfigured (503) and documents with their references as sent. */
    images?: false;
    /** Hermes is registered (a thread can be continued); default yes. */
    hermes?: boolean;
    /** The factory's chats are registered (a memo can name one as its receiver); default no. */
    chats?: boolean;
    /** `Destination.stop` of the handlers' fake; default none, so nothing ever runs. */
    stopTurn?: Destination["stop"];
    /** `Destination.warmUp` of a call start; default none. */
    warmUp?: Destination["warmUp"];
    /** The model presets; default none. */
    presets?: Presets;
    /** The models a preset may be given; default the fake destination's. */
    presetModels?: () => Promise<ModelCatalog>;
    /** The collector behind the telemetry relay; default a recording fake, `{down: true}` rejects. */
    otlp?: ReturnType<typeof fakeOtlpExporter>;
    /** `false` leaves the telemetry relay unconfigured (503). */
    telemetry?: false;
    /** The audio door's live routes; default a fake with no script, `false` leaves calls unconfigured (503). */
    live?: FakeLiveDoor | false;
    /** `false` is `IRIS_CALLS=off`; default on. */
    callsOn?: false;
    /** `FACTORY_CONSOLE_URL`; default none. */
    factoryConsoleUrl?: string;
    /** How long a speaker of a call is quiet before the run is stored as a message; default the service's. */
    callFlushMs?: number;
    callSettleMs?: number;
    /** The server's wait for the caller to finish; default none, as a test says its words at once. */
    callHoldMs?: number;
    /** What times the settle wait; default the host's. */
    callTimer?: Timer;
    callProgressGapMs?: number;
    /** What a call reads its appointments from; default none. */
    callAgenda?: Agenda;
    /** Names an ended call; default none, as most tests end calls without looking at their headline. */
    callSummarizer?: Pick<Summarizer, "title">;
  } = {},
) {
  const { store, clock, db } = testStore();
  const base = createMemoEvents();
  let listeners = 0;
  const events: MemoEvents = {
    publish: (e) => base.publish(e),
    subscribe(listener) {
      listeners++;
      const off = base.subscribe(listener);
      return () => {
        listeners--;
        off();
      };
    },
  };
  const baseProgress = options.progress ?? createReplyProgress();
  let progressListeners = 0;
  const progress: ReplyProgress = {
    partial: (id) => baseProgress.partial(id),
    begin: (id) => baseProgress.begin(id),
    subscribe(listener) {
      progressListeners++;
      const off = baseProgress.subscribe(listener);
      return () => {
        progressListeners--;
        off();
      };
    },
  };
  const audio = fakeAudio();
  const devices = createSqliteDeviceStore({ db, clock });
  const presence = createMemoryPresence({ clock });
  const asks = createAskService({ store: createSqliteAskStore({ db }), devices, clock });
  const replyAsks = createReplyAsks({ asks, store });
  const callStore = createSqliteCallStore({ db });
  let calls: CallService | undefined;
  const callTurns: CallTurns = { taskOf: (memoId) => calls?.turns.taskOf(memoId) ?? null };
  const handlers =
    typeof options.handlers === "function"
      ? options.handlers(store, { asks, replyAsks, callTurns })
      : (options.handlers ?? {});
  const runner = createRunner({
    store,
    handlers,
    events,
    clock,
    ...(options.sleep && { sleep: options.sleep }),
  });
  const memos = createMemoService({
    store,
    runner,
    events,
    audio,
    clock,
    maxSegmentBytes: options.maxSegmentBytes ?? 1024,
    hermes: options.hermes ?? true,
    chats: options.chats ?? false,
    stopTurn: options.stopTurn,
    replyAsks,
    presets: options.presets,
    callMessages: (threadId) => callStore.threadMessages(threadId),
  });
  replyAsks.answerWith(memos);
  const pins = createPinService({ store: createSqlitePinStore({ db }), clock });
  const live = options.live === false ? undefined : (options.live ?? fakeLiveDoor());
  calls = createCallService({
    store: callStore,
    door: live,
    warmUp: options.warmUp,
    memos,
    memoStore: store,
    agenda: options.callAgenda,
    summarizer: options.callSummarizer,
    memoChanged: (memoId) => {
      const memo = store.getMemo(memoId);
      if (memo) events.publish(memoEvent({ memo, step: null, clock, flagChange: true }));
    },
    pins,
    progress,
    clock,
    settleMs: options.callSettleMs ?? 0,
    holdMs: options.callHoldMs ?? 0,
    pushReply: async (memoId) => {
      const memo = store.getMemo(memoId);
      if (memo) await handlers.notify?.({ memo });
    },
    ...(options.callTimer && { timer: options.callTimer }),
    progressGapMs: options.callProgressGapMs ?? 0,
    ...(options.callFlushMs !== undefined && { flushMs: options.callFlushMs }),
  });
  const combiner = options.combiner ?? fakeCombiner();
  const speaker = options.speaker === false ? undefined : (options.speaker ?? fakeSpeaker());
  const assets = options.assets ?? fakeAssetStore();
  const speechCache = fakeSpeechCache();
  const imageStore = fakeImageStore(clock);
  const images: Images | undefined =
    options.images === false
      ? undefined
      : createImages({
          store: imageStore,
          normalizer: options.imageNormalizer ?? ffmpegImageNormalizer,
          clock,
          referrers: documentReferrers({ store, assets, asks, pins }),
        });
  const media = createMemoMedia({
    store,
    audio,
    combiner,
    speaker,
    speechCache,
    assets,
    images,
  });
  const notifier = fakeNotifier();
  const posts = createPostService({
    store: createSqlitePostStore({ db, clock }),
    memos: store,
    events,
    clock,
    replyAssets: createReplyAssets({
      store,
      assets,
      renderer: fakeDiagramRenderer(),
      onCommitted: replyAsks.sync,
    }),
    notifier,
  });
  const otlp = options.otlp ?? fakeOtlpExporter();
  const relayLog: Array<{ event: string; fields: Record<string, unknown> }> = [];
  const telemetry = createTelemetryRelay({
    exporter: otlp,
    nodeEnv: "test",
    log: (event, fields) => relayLog.push({ event, fields }),
  });
  const app = createApp({
    deviceTokens: parseDeviceTokens(TOKENS),
    memos,
    stats: createSqliteStatsStore({ db, clock }),
    devices,
    presence,
    asks,
    pins,
    posts,
    calls,
    callsOn: options.callsOn !== false,
    factoryConsoleUrl: options.factoryConsoleUrl,
    factoryChats: options.chats ?? false,
    media,
    images,
    presets: options.presets,
    presetModels: options.presetModels ?? fakeDestination().models,
    telemetry: options.telemetry === false ? undefined : telemetry,
    progress,
    sseKeepaliveMs: options.sseKeepaliveMs,
    closing: options.closing,
  });
  return {
    app,
    db,
    store,
    clock,
    events,
    progress,
    audio,
    assets,
    runner,
    memos,
    devices,
    presence,
    asks,
    replyAsks,
    pins,
    posts,
    calls,
    live,
    notifier,
    combiner,
    speaker,
    speechCache,
    images,
    imageStore,
    otlp,
    telemetry,
    relayLog,
    listenerCount: () => listeners,
    progressListenerCount: () => progressListeners,
  };
}

export type TestApp = ReturnType<typeof testApp>["app"];

/** `app.handle` with a JSON body and bearer auth by default. */
export function call(
  app: TestApp,
  params: {
    method?: string;
    path: string;
    headers?: Record<string, string>;
    json?: unknown;
    body?: Uint8Array;
    signal?: AbortSignal;
  },
) {
  const { method = "GET", path, headers = PHONE, json, body, signal } = params;
  return app.handle(
    new Request(`http://iris.test${path}`, {
      method,
      headers: { ...headers, ...(json !== undefined && { "content-type": "application/json" }) },
      ...(json !== undefined && { body: JSON.stringify(json) }),
      ...(body !== undefined && { body }),
      ...(signal && { signal }),
    }),
  );
}

/** Trivial handlers for every step: the pipeline runs transcribe → act → summarize → notify with no external calls. */
export const fakeHandlers: Required<Omit<StepHandlers, "actChat">> = {
  transcribe: async () => ({}),
  act: async () => ({}),
  summarize: async () => ({}),
  notify: async () => ({}),
};
