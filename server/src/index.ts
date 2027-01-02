import { mkdirSync } from "node:fs";
import { join } from "node:path";
import { createLifecycle, drainListener } from "basalt-server/lifecycle";
import { startTelemetry } from "basalt-server/telemetry";
import { createFsAudioStore } from "./adapters/audio-fs.js";
import { createSqliteMemoStore, openDatabase } from "./adapters/sqlite.js";
import { createSqliteAskStore } from "./adapters/sqlite-asks.js";
import { createSqlitePinStore } from "./adapters/sqlite-pins.js";
import { createSqlitePresetStore } from "./adapters/sqlite-presets.js";
import { createPinService } from "./pin/service.js";
import { createSqlitePostStore } from "./adapters/sqlite-posts.js";
import { createSqliteCallStore } from "./adapters/sqlite-calls.js";
import { createCallService, type CallService } from "./call/service.js";
import { createPostService } from "./post/service.js";
import { createSqliteDeviceStore } from "./adapters/sqlite-devices.js";
import { createApp } from "./app.js";
import { createAskService, createAskSweeper } from "./ask/service.js";
import { compose } from "./compose.js";
import { createMemoEvents, memoEvent } from "./memo/events.js";
import { createPresets } from "./memo/presets.js";
import { createReplyProgress } from "./memo/progress.js";
import { createMemoMedia } from "./memo/media.js";
import { createImages } from "./media/images.js";
import { documentReferrers } from "./media/referrers.js";
import { createBusyCount } from "./memo/busy.js";
import { createAudioRetention } from "./memo/audio-retention.js";
import { createPurger } from "./memo/purge.js";
import { createRunner } from "./memo/runner.js";
import { createReplyAssets } from "./memo/reply-assets.js";
import { createReplyAsks } from "./memo/reply-asks.js";
import { createMemoService } from "./memo/service.js";
import { createAskPushes } from "./notify/asks.js";
import { createNotifyLifecycle } from "./notify/lifecycle.js";
import { bindPhaseUpdates } from "./notify/phases.js";
import { createStepHandlers } from "./pipeline/steps.js";
import { systemClock } from "./ports/clock.js";
import { exportConfig } from "./telemetry/export-config.js";
import { lifecycleConsole, log } from "./telemetry/log.js";
import { deploymentEnvironmentName } from "./telemetry/log-format.js";

// Production composition: the one place adapters meet ports is `compose`; this file is process concerns.

// The drain: the listener drains within basalt-server's own bounds (5 s with admission open, then 5 s to close), then the
// running step and pushes get DRAIN_DEADLINE_MS. The lifecycle's own deadline covers both plus the telemetry flush, and the
// LaunchAgent's ExitTimeOut (launchd/*.plist.template, 60 s) must stay above it.
const DRAIN_DEADLINE_MS = 30_000;
const LIFECYCLE_DEADLINE_MS = 50_000;

// First: it owns signals, crashes and boot failures. The version is read here because `env.js` parses at import.
const lifecycle = createLifecycle({
  version: process.env["GIT_SHA"],
  deadlineMs: LIFECYCLE_DEADLINE_MS,
  console: lifecycleConsole,
});

const { env } = await lifecycle.boot("environment", () => import("./env.js"));

const telemetry = await lifecycle.boot("telemetry", () =>
  startTelemetry({
    ...exportConfig(env),
    serviceName: env.OTEL_SERVICE_NAME,
    namespace: "iris",
    appEnv: deploymentEnvironmentName(env.NODE_ENV),
    gitSha: env.GIT_SHA,
    hostName: env.IRIS_HOST_NAME,
  }),
);
// Registered at once, so a boot that fails below still sends its records. Last, so the drain's own spans and logs still leave.
lifecycle.onDrain("telemetry", () => telemetry.shutdown(), { last: true });

const db = await lifecycle.boot("migrations", () => {
  mkdirSync(env.IRIS_DATA, { recursive: true });
  return openDatabase(join(env.IRIS_DATA, "iris.db"));
});

const server = await lifecycle.boot("composition", () => {
  const clock = systemClock;
  const store = createSqliteMemoStore({ db, clock });
  const devices = createSqliteDeviceStore({ db, clock });
  const asks = createAskService({ store: createSqliteAskStore({ db }), devices, clock });
  const askSweeper = createAskSweeper({ asks });
  const pins = createPinService({ store: createSqlitePinStore({ db }), clock });
  const events = createMemoEvents();
  const presets =
    env.IRIS_MODEL_PRESETS &&
    createPresets(env.IRIS_MODEL_PRESETS, createSqlitePresetStore({ db, clock }));
  const progress = createReplyProgress();
  const audio = createFsAudioStore(join(env.IRIS_DATA, "audio"));

  // A missing downstream leaves its step without a handler: memos park there and /health says so.
  const {
    ports,
    stats,
    degraded,
    deviceTokens,
    notifier,
    presence,
    closeTransport,
    telemetry: relay,
  } = compose({ env, db, devices, clock, dataDir: env.IRIS_DATA });

  const replyAsks = createReplyAsks({ asks, store });
  const replyAssets = createReplyAssets({
    store,
    assets: ports.assets,
    renderer: ports.diagrams,
    onCommitted: replyAsks.sync,
    ...(ports.factory && { factory: ports.factory }),
  });
  const images = createImages({
    store: ports.imageStore,
    normalizer: ports.imageNormalizer,
    clock,
    referrers: documentReferrers({ store, assets: ports.assets, asks, pins }),
  });
  // The calls need the memo service, which needs the handlers, which need the calls' turns: the turns are read through this.
  const callStore = createSqliteCallStore({ db });
  let calls: CallService | undefined;
  const handlers = createStepHandlers({
    calls: { taskOf: (memoId) => calls?.turns.taskOf(memoId) ?? null },
    store,
    audio,
    replyAssets,
    transcriber: ports.transcriber,
    destination: ports.destination,
    factoryChat: ports.factoryChat,
    summarizer: ports.summarizer,
    notifier,
    progress,
    replyAsks,
    presets,
    images,
  });
  log("runner.handlers_registered", { steps: Object.keys(handlers) });
  const retention = createAudioRetention({ store, audio, clock });
  const runner = createRunner({
    store,
    handlers,
    events,
    clock,
    onNotified: (id) => retention.release(id),
  });
  const notifyLifecycle = createNotifyLifecycle({
    phases: bindPhaseUpdates({ events, store, devices, notifier, progress }),
    asks: createAskPushes({ asks, notifier, clock }),
    closeTransport,
  });
  const memos = createMemoService({
    store,
    runner,
    events,
    audio,
    clock,
    maxSegmentBytes: env.IRIS_MAX_SEGMENT_BYTES,
    hermes: ports.destination !== undefined,
    chats: ports.factoryChat !== undefined,
    stopTurn: ports.destination?.stop,
    replyAsks,
    presets,
    callMessages: (threadId) => callStore.threadMessages(threadId),
  });
  replyAsks.answerWith(memos);
  const liveCalls = createCallService({
    store: callStore,
    door: ports.live,
    warmUp: ports.destination?.warmUp,
    memos,
    memoStore: store,
    agenda: ports.agenda,
    summarizer: ports.summarizer,
    memoChanged: (memoId) => {
      const memo = store.getMemo(memoId);
      if (memo) events.publish(memoEvent({ memo, step: null, clock, flagChange: true }));
    },
    pins,
    progress,
    clock,
    pushReply: async (memoId) => {
      const memo = store.getMemo(memoId);
      if (memo) await handlers.notify?.({ memo });
    },
  });
  calls = liveCalls;
  const posts = createPostService({
    store: createSqlitePostStore({ db, clock }),
    memos: store,
    events,
    clock,
    replyAssets,
    notifier,
  });
  const purger = createPurger({
    store,
    audio,
    speechCache: ports.speechCache,
    assets: ports.assets,
    retention,
    images,
    clock,
  });
  const media = createMemoMedia({
    store,
    audio,
    combiner: ports.combiner,
    speaker: ports.speaker,
    speechCache: ports.speechCache,
    assets: ports.assets,
    images,
  });

  const closing = new AbortController();
  const app = createApp({
    deviceTokens,
    degraded,
    health: lifecycle.health,
    memos,
    stats,
    devices,
    asks,
    pins,
    posts,
    calls: liveCalls,
    callsOn: env.IRIS_CALLS === "on",
    factoryConsoleUrl: env.FACTORY_CONSOLE_URL,
    factoryChats: ports.factoryChat !== undefined,
    media,
    images,
    presets,
    presetModels: ports.destination?.models,
    notifier,
    presence,
    telemetry: relay,
    progress,
    closing: closing.signal,
    inflight: createBusyCount({
      stepsRunning: () => runner.inflightIds().length,
      calls: () => liveCalls.liveCount(),
      store,
      clock,
    }),
  });
  return {
    app,
    closing,
    degraded,
    runner,
    calls: liveCalls,
    notifyLifecycle,
    purger,
    replyAssets,
    relay,
    askSweeper,
  };
});
const {
  app,
  closing,
  degraded,
  runner,
  calls: liveCalls,
  notifyLifecycle,
  purger,
  replyAssets,
  relay,
  askSweeper,
} = server;

await lifecycle.boot("listener", () => app.listen({ port: env.PORT, hostname: env.HOST }));
log("server.start", { port: env.PORT, host: env.HOST, degraded });

// The drain runs in this order. Nothing new starts first; before the work drains, so a 50-memo sweep ends after its
// current memo and does not hold the deadline.
lifecycle.onDrain("new work", () => {
  runner.stop();
  purger.stop();
  askSweeper.stop();
  replyAssets.stop();
  notifyLifecycle.stopReminders();
});
// A live call ends before the event streams close: its entry gets its length and no new Hermes task starts.
lifecycle.onDrain("calls", () => liveCalls.stop());
lifecycle.onDrain("event streams", () => closing.abort());
lifecycle.onDrain("listener", async () => {
  // The long polls ended with the event streams; a request still running at the bound is cut.
  if (app.server) await drainListener(app.server);
  await app.stop(true);
});
lifecycle.onDrain("work", async () => {
  // Only now that no request can create or close an ask: the events stop pushing, then the pushes in flight are awaited.
  notifyLifecycle.stop();
  const drained = await Promise.race([
    Promise.all([
      runner.idle(),
      notifyLifecycle.idle(),
      purger.idle(),
      replyAssets.idle(),
      liveCalls.idle(),
    ]).then(() => true),
    Bun.sleep(DRAIN_DEADLINE_MS).then(() => false),
  ]);
  // A step or push is still running: closing the DB would only turn its completion into an error.
  if (!drained) return log("shutdown.drain_timeout", { inflight: runner.inflightIds() });
  await notifyLifecycle.close();
  db.close();
});
lifecycle.onDrain("client relay", () => relay.idle());
await lifecycle.boot("schedules", () => {
  // Soft-deleted memos past their undo window: on boot, then every minute.
  purger.start();
  // Open asks past their fallback or expiry time lapse, closed ones past 30 days go: on boot, then every 15 s.
  askSweeper.start();
  // The ask pushes: a reminder pass every 15 s, one per open ask 30 minutes before its fallback or expiry (notify/asks.ts).
  notifyLifecycle.start();
  // A call a crash left live is ended (its length is the clock's) and its door session closed.
  liveCalls.recover().catch((err: unknown) => log("call.recover_failed", { error: String(err) }));
  // Resume memos that were mid-pipeline when the process stopped; never blocks the boot.
  runner.driveAll().catch((err: unknown) => log("runner.drive_all_failed", { error: String(err) }));
  // Files a crash between a commit and its prune left under assets/: at most SWEEP_LIMIT memo directories per start.
  void replyAssets.sweep();
});
