import type { Database } from "bun:sqlite";
import { join } from "node:path";
import { createFsAssetStore } from "./adapters/assets-fs.js";
import { ffmpegImageNormalizer } from "./adapters/image-ffmpeg.js";
import { createFsImageStore } from "./adapters/images-fs.js";
import { createOtlpForwarder } from "./adapters/otlp-forwarder.js";
import { createPeleRenderer } from "./adapters/diagram-pele.js";
import { createMemoryPresence } from "./adapters/presence-memory.js";
import { createFsSpeechCache } from "./adapters/speech-fs.js";
import { createAgwClient } from "./adapters/agw-client.js";
import { createFactoryArtifacts } from "./adapters/factory-artifacts.js";
import { createFactoryChat } from "./adapters/factory-chat.js";
import { createAgwSummarizer } from "./adapters/agw.js";
import { createAudioDoorClient } from "./adapters/audio-door-client.js";
import { createAudioDoorSpeaker } from "./adapters/audio-door-speaker.js";
import { createAudioDoorLive } from "./adapters/live-door.js";
import { createArgoAgenda } from "./adapters/argo-agenda.js";
import { createAudioDoorTranscriber, ffmpegCombiner } from "./adapters/audio-door.js";
import { createHermesDestination } from "./adapters/hermes.js";
import { createSqliteStatsStore } from "./adapters/sqlite-stats.js";
import type { env as parsedEnv } from "./env.js";
import { parseDeviceTokens } from "./http/auth.js";
import { selectNotifier } from "./notify/select.js";
import type { Agenda } from "./ports/agenda.js";
import type { AudioCombiner } from "./ports/audio.js";
import type { Clock } from "./ports/clock.js";
import type { DeviceStore } from "./ports/devices.js";
import type { Destination } from "./ports/destination.js";
import type { LiveDoor } from "./ports/live.js";
import type { FactoryArtifacts } from "./ports/factory-artifacts.js";
import type { FactoryChat } from "./ports/factory-chat.js";
import {
  FAKE_ARTIFACTS,
  FAKE_CALL_SCRIPT,
  fakeAgenda,
  fakeAssetStore,
  fakeDiagramRenderer,
  fakeDestination,
  fakeFactoryArtifacts,
  fakeFactoryChat,
  fakeImageStore,
  fakeLiveDoor,
  fakeNotifier,
  fakeSpeaker,
  fakeSpeechCache,
  fakeSummarizer,
  fakeTranscriber,
  scriptedDestination,
} from "./ports/fakes.js";
import type { ImageNormalizer } from "./ports/images.js";
import type { Notifier } from "./ports/notifier.js";
import type { Speaker } from "./ports/speaker.js";
import type { Summarizer } from "./ports/summarizer.js";
import type { Transcriber } from "./ports/transcriber.js";
import { fakeOtlpExporter } from "./telemetry/fakes.js";
import { log } from "./telemetry/log.js";
import { exportConfig } from "./telemetry/export-config.js";
import { createTelemetryRelay } from "./telemetry/relay.js";

/** The slice of the parsed env the composition reads; every field optional so tests pass literals. */
export type ComposeEnv = Partial<
  Pick<
    typeof parsedEnv,
    | "IRIS_FAKES"
    | "IRIS_DEVICE_TOKENS"
    | "NODE_ENV"
    | "OTEL_EXPORTER_OTLP_ENDPOINT"
    | "OTEL_EXPORTER_OTLP_HEADERS"
    | "OTEL_EXPORTER_OTLP_AUTHORIZATION"
    | "OTEL_EXPORTER_OTLP_AUTH_SCHEME"
    | "AUDIO_DOOR_URL"
    | "AUDIO_DOOR_TOKEN"
    | "AUDIO_DOOR_LIVE_LOOPBACK"
    | "IRIS_AGENDA"
    | "IRIS_CALL_VOICE"
    | "AGW_URL"
    | "AGW_API_SECRET"
    | "HERMES_URL"
    | "HERMES_TOKEN"
    | "IRIS_TOOL_LABELS"
    | "FACTORY_URL"
    | "FACTORY_READ_TOKEN"
    | "FACTORY_CONSOLE_URL"
    | "FACTORY_CALLER_TOKEN"
    | "APNS_KEY_P8"
    | "APNS_KEY_ID"
    | "APNS_TEAM_ID"
    | "APNS_TOPIC"
  >
>;

// One MPEG-1 Layer III frame (128 kbps, 44.1 kHz, 417 bytes) of silence: sniffs as audio/mpeg.
const MP3_FRAME = new Uint8Array(417);
MP3_FRAME.set([0xff, 0xfb, 0x90, 0x00]);

/** Every downstream port as a deterministic in-memory fake (`IRIS_FAKES=1`, see `make e2e`). */
const fakePorts = () => ({
  transcriber: fakeTranscriber(),
  // Like Hermes: a session per memo, and (as the `iris` skill would) a kind, a headline and two tool names.
  destination: scriptedDestination(
    fakeDestination({
      sessionPerMemo: true,
      // Spaced wider than the 150 ms delta coalescing, so `make e2e` sees separate `memo.delta` events.
      stream: {
        chunks: ["Notiert. ", "Zwei Dinge ", "sind erledigt.", `\n\n${FAKE_ARTIFACTS}`],
        gapMs: 200,
      },
    }),
  ),
  // German like the fake Hermes above: `make demo-apple` shows these words to the owner's German interface.
  summarizer: fakeSummarizer({
    result: { summary: { headline: "Notiz", detail: "Details", spoken: "Gesprochen." } },
  }),
  factory: fakeFactoryArtifacts(),
  factoryChat: fakeFactoryChat(),
  // A call that asks one question and delegates it, so `make e2e` runs a whole call.
  live: fakeLiveDoor({ script: FAKE_CALL_SCRIPT }),
  notifier: fakeNotifier(),
  agenda: fakeAgenda(),
  speaker: fakeSpeaker({ result: { bytes: MP3_FRAME } }),
  speechCache: fakeSpeechCache(),
  assets: fakeAssetStore(),
  imageStore: fakeImageStore(),
  diagrams: fakeDiagramRenderer(),
  otlp: fakeOtlpExporter(),
});

/**
 * The one place a downstream port is chosen: a fake (`IRIS_FAKES`), the real adapter (its env is
 * set) or nothing, which leaves the step without a handler and adds its name to `degraded`.
 * Adapters only build clients here, they make no network call. A new port is one line in the
 * `ports` object below, one in `fakePorts`, and its env var in `env.ts`.
 *
 * The combiner is real ffmpeg even in fakes mode, so `/audio` serves genuine m4a with working
 * Range; tests inject a fake one.
 */
export function compose(deps: {
  env: ComposeEnv;
  /** The memo database: the read-only stats store is built over it (always, fakes mode included). */
  db: Database;
  devices: DeviceStore;
  clock: Clock;
  /** `IRIS_DATA`; the speech cache lives under `<dataDir>/speech`, reply assets under `<dataDir>/assets`, uploaded images under `<dataDir>/images`. */
  dataDir: string;
  combiner?: AudioCombiner;
  imageNormalizer?: ImageNormalizer;
}) {
  const { env, db, devices, clock, dataDir } = deps;
  const degraded: string[] = [];
  if (!env.OTEL_EXPORTER_OTLP_ENDPOINT) degraded.push("otel");

  const fakes = env.IRIS_FAKES ? fakePorts() : undefined;
  // Which Macs are in use: always real and in memory (it holds a time per Mac, nothing downstream).
  const presence = createMemoryPresence({ clock });
  if (fakes) {
    degraded.push("fakes");
    log("server.fakes_mode", { warning: "ALL DOWNSTREAMS ARE FAKES: NOT FOR PRODUCTION" });
  }

  const deviceTokens = parseDeviceTokens(env.IRIS_DEVICE_TOKENS ?? "");
  if (deviceTokens.length === 0) degraded.push("device-tokens");

  /** The fake in fakes mode, else `real()`; a missing port is recorded in `degraded` under `name`. */
  const choose = <T>(name: string, fake: T | undefined, real: () => T | undefined) => {
    const port = fake ?? real();
    if (!port) degraded.push(name);
    return port;
  };

  // The door needs its URL and its token together; STT and TTS share the one client.
  const audioDoor =
    env.AUDIO_DOOR_URL && env.AUDIO_DOOR_TOKEN
      ? createAudioDoorClient({ baseUrl: env.AUDIO_DOOR_URL, token: env.AUDIO_DOOR_TOKEN })
      : undefined;

  // The host needs its URL and its bearer together.
  const agw =
    env.AGW_URL && env.AGW_API_SECRET
      ? createAgwClient({ baseUrl: env.AGW_URL, secret: env.AGW_API_SECRET })
      : undefined;

  const ports = {
    transcriber: choose<Transcriber>("transcribe", fakes?.transcriber, () =>
      audioDoor ? createAudioDoorTranscriber({ client: audioDoor }) : undefined,
    ),
    // Hermes is the one destination; `act` is degraded without it.
    destination: choose<Destination>("act", fakes?.destination, () =>
      env.HERMES_URL && env.HERMES_TOKEN
        ? createHermesDestination({
            baseUrl: env.HERMES_URL,
            token: env.HERMES_TOKEN,
            toolLabels: env.IRIS_TOOL_LABELS,
          })
        : undefined,
    ),
    // Live voice calls (`src/call/`) ride the audio door's live routes; without the door, `POST /v1/calls` is 503.
    live: choose<LiveDoor>("calls", fakes?.live, () =>
      audioDoor
        ? createAudioDoorLive({
            client: audioDoor,
            voice: env.IRIS_CALL_VOICE ?? "flitz",
            loopback: env.AUDIO_DOOR_LIVE_LOOPBACK === true,
          })
        : undefined,
    ),
    // The appointments a call starts with. Off (unset) is a choice, not a fault, so it is not `degraded`.
    agenda:
      fakes?.agenda ??
      ((env.IRIS_AGENDA === "argo" ? createArgoAgenda() : undefined) satisfies Agenda | undefined),
    summarizer: choose<Summarizer>("summarize", fakes?.summarizer, () =>
      agw ? createAgwSummarizer({ client: agw }) : undefined,
    ),
    speaker: choose<Speaker>("speech", fakes?.speaker, () =>
      audioDoor ? createAudioDoorSpeaker({ client: audioDoor }) : undefined,
    ),
    // Iris's one write to the factory: a memo of the owner into one of its chats. Without it a memo cannot name a chat.
    factoryChat: choose<FactoryChat>("factory-chat", fakes?.factoryChat, () =>
      env.FACTORY_URL && env.FACTORY_CALLER_TOKEN
        ? createFactoryChat({ url: env.FACTORY_URL, token: env.FACTORY_CALLER_TOKEN })
        : undefined,
    ),
    // A read of an artifact's title for an `iris-doc artifact=<id>` fence. Without it, or without the Console's address the
    // apps open the card at, such a fence stays a code block.
    factory: choose<FactoryArtifacts>("factory", fakes?.factory, () =>
      env.FACTORY_URL && env.FACTORY_READ_TOKEN && env.FACTORY_CONSOLE_URL
        ? createFactoryArtifacts({
            url: env.FACTORY_URL,
            token: env.FACTORY_READ_TOKEN,
          })
        : undefined,
    ),
    // Always present, never degraded.
    combiner: deps.combiner ?? ffmpegCombiner,
    speechCache: fakes?.speechCache ?? createFsSpeechCache(join(dataDir, "speech")),
    assets: fakes?.assets ?? createFsAssetStore(join(dataDir, "assets")),
    // Uploaded images, under `<dataDir>/images`; the normaliser is real ffmpeg even in fakes mode, like the combiner.
    imageStore: fakes?.imageStore ?? createFsImageStore(join(dataDir, "images")),
    imageNormalizer: deps.imageNormalizer ?? ffmpegImageNormalizer,
    diagrams: fakes?.diagrams ?? createPeleRenderer(),
  };

  // APNs when all four APNS_* are set, else the log stand-in (a dev setup, so not `degraded`).
  const selected: {
    notifier: Notifier;
    kind: string;
    close?: (() => Promise<void>) | undefined;
  } = fakes
    ? { notifier: fakes.notifier, kind: "fakes" }
    : selectNotifier({ apns: env, devices, clock, presence });
  log("notifier.selected", { kind: selected.kind });

  // Always present, never degraded: with no OTLP endpoint (already `otel` in `degraded`) the exporter is a no-op.
  const telemetry = createTelemetryRelay({
    exporter: fakes?.otlp ?? createOtlpForwarder(exportConfig(env)),
    nodeEnv: env.NODE_ENV ?? "development",
  });

  return {
    ports,
    stats: createSqliteStatsStore({ db, clock }),
    telemetry,
    degraded,
    deviceTokens,
    notifier: selected.notifier,
    presence,
    notifierKind: selected.kind,
    closeTransport: selected.close,
  };
}
