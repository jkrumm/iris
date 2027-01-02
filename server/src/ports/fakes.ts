import { threadTitle, type Summary } from "../memo/memo.js";
import type { Agenda, Appointment } from "./agenda.js";
import type { ApnsResult, ApnsTransport } from "./apns.js";
import type { AssetStore } from "./assets.js";
import type { AudioCombiner } from "./audio.js";
import { imageSize, sniffImageType } from "../media/sniff.js";
import type { Clock, Timer } from "./clock.js";
import type { ImageNormalizer, ImageStore, ImageType, StoredImage } from "./images.js";
import type { DiagramRenderer, RenderedDiagram } from "./diagram.js";
import type { Delivery, DeliveryMeta, Destination } from "./destination.js";
import type { FactoryArtifacts } from "./factory-artifacts.js";
import type { ChatDelivery, FactoryChat } from "./factory-chat.js";
import {
  LiveDoorError,
  type LiveClosed,
  type LiveDoor,
  type LiveEvent,
  type LiveSession,
  type LiveTransport,
  type SidebandHandlers,
} from "./live.js";
import type { Notifier } from "./notifier.js";
import type { Speaker, Speech, SpeechCache } from "./speaker.js";
import type { Summarization, Summarizer } from "./summarizer.js";
import type { Transcriber, TranscriptionResult } from "./transcriber.js";

// Deterministic in-memory ports. Each records its calls; `failWith` makes every call throw it.

type Calls<P> = { calls: P[] };
type Options<R> = { result?: Partial<R>; failWith?: Error };

export function fakeAgenda(
  options: { appointments?: Appointment[]; failWith?: Error } = {},
): Agenda & Calls<Parameters<Agenda["read"]>[0]> {
  const calls: Parameters<Agenda["read"]>[0][] = [];
  return {
    calls,
    async read(params) {
      calls.push(params);
      if (options.failWith) throw options.failWith;
      return options.appointments ?? [];
    },
  };
}

export function fakeTranscriber(
  options: Options<TranscriptionResult> = {},
): Transcriber & Calls<Parameters<Transcriber["transcribe"]>[0]> {
  const calls: Parameters<Transcriber["transcribe"]>[0][] = [];
  return {
    calls,
    async transcribe(params) {
      calls.push(params);
      if (options.failWith) throw options.failWith;
      return { text: "hello iris", audioSeconds: 12.5, ...options.result };
    },
  };
}

const fakeFence = (info: string, body: string) => `\`\`\`${info}\n${body}\n\`\`\``;
const fakeShow = (spec: object) => fakeFence("iris-show", JSON.stringify(spec));

/**
 * The tail of the fake Hermes's reply (`make e2e`): an `iris-show` fence of every spec type (the chart in all four kinds) and an
 * `iris-doc` in markdown and in html, so the artifacts ride the whole pipeline. Eight show specs, two documents, none invalid.
 */
export const FAKE_ARTIFACTS = [
  fakeShow({
    type: "table",
    title: "Aufgaben",
    columns: ["Aufgabe", "Erledigt"],
    rows: [
      ["Notieren", true],
      ["Ausliefern", true],
    ],
  }),
  ...(["bar", "line", "area", "pie"] as const).map((kind) =>
    fakeShow({
      type: "chart",
      kind,
      x: ["Mo", "Di"],
      series: [{ name: "Notizen", values: [2, 1] }],
    }),
  ),
  fakeShow({ type: "stat", items: [{ label: "Memos", value: 3, delta: 1 }] }),
  fakeShow({ type: "list", items: [{ text: "Eins" }] }),
  fakeShow({ type: "callout", tone: "success", body: "Alles in Ordnung." }),
  fakeFence('iris-doc title="Notizen" format=markdown', "# Notizen"),
  fakeFence("iris-doc format=html", "<h1>Notizen</h1>"),
].join("\n\n");

/** What the fake Hermes reports for every turn: a kind, a headline and two tool names, as the `iris` skill's block would. */
export const FAKE_META: DeliveryMeta = {
  kind: "note",
  headline: "Hermes headline",
  actions: ["fake_search", "fake_write"],
  steps: [
    { step: 1, tool: "fake_search", state: "done", title: "Fake search", ms: 40 },
    { step: 2, tool: "fake_write", state: "done", title: "Fake write", ms: 25 },
  ],
};

/** The models `fakeDestination` lists; the ids are the shape Hermes lists them in. */
export const FAKE_MODEL_CATALOG = {
  provider: "gateway",
  models: ["claude-haiku-5-5", "claude-sonnet-5-6", "claude-opus-5-6"],
};

/**
 * Stands for Hermes: every delivery names its thread (the ref, kind `hermes`) and carries `FAKE_META`. `sessionPerMemo` names the
 * session after the memo like Hermes does; otherwise every memo shares one session (`session-1`). `stream` makes a delivery
 * with an `onProgress` report one tool and then the chunks (the first led by "\n\n" like Hermes's deltas), `gapMs` apart; when
 * `result.replyText` is not set, the reply is the chunks joined.
 */
export function fakeDestination(
  options: Options<Delivery> & {
    sessionPerMemo?: boolean;
    stream?: { chunks: string[]; gapMs: number; tool?: string };
  } = {},
): Destination & Calls<Parameters<Destination["deliver"]>[0]> {
  const calls: Parameters<Destination["deliver"]>[0][] = [];
  return {
    calls,
    async stop() {
      return "not_running";
    },
    async models() {
      return FAKE_MODEL_CATALOG;
    },
    async deliver(params) {
      calls.push(params);
      if (options.failWith) throw options.failWith;
      // A continuation lands in its thread's session; otherwise one shared session, or (`sessionPerMemo`) one per memo like Hermes.
      const ref = params.threadId ?? (options.sessionPerMemo ? params.memoId : "session-1");
      const { stream } = options;
      const delivery: Delivery = {
        ref,
        replyText: stream ? stream.chunks.join("") : "done",
        meta: FAKE_META,
        ...options.result,
      };
      if (stream && params.onProgress) {
        const tool = stream.tool ?? "fake_search";
        const step = { step: 1, tool, state: "started" as const, title: tool };
        params.onProgress({ type: "step", step });
        params.onProgress({ type: "step", step: { ...step, state: "done", ms: 10 } });
        for (const [i, chunk] of stream.chunks.entries()) {
          if (i > 0) await new Promise((resolve) => setTimeout(resolve, stream.gapMs));
          params.onProgress({ type: "text", delta: i === 0 ? `\n\n${chunk}` : chunk });
        }
      }
      if (!delivery.thread) {
        delivery.thread = {
          id: delivery.ref,
          kind: "hermes",
          title: threadTitle(params.transcript),
        };
      }
      return delivery;
    },
  };
}

const SCRIPTED_ASK_FENCE = "```iris-ask";

/**
 * A fake Hermes a scenario can steer through the memo's text (`make demo`): a transcript that opens with an `iris-ask` fence is
 * answered with a short lead-in and that fence, so the question and any `iris-show` fence after it ride the real reply path; the turn
 * that continues such a conversation confirms what it was told. Every other transcript goes to `inner` unchanged.
 */
export function scriptedDestination(inner: Destination): Destination {
  const scripted = new Set<string>();
  return {
    stop: (memoId) => inner.stop(memoId),
    ...(inner.models && { models: inner.models }),
    async deliver(params) {
      // An answer to posts is echoed with what it carried, so a driver (`make e2e`) can read what the turn was told.
      if (params.preface !== undefined) {
        const { onProgress: _, ...answer } = params;
        const echoed = await inner.deliver(answer);
        return { ...echoed, replyText: `${params.preface}\n\n${params.transcript}` };
      }
      const opens = params.transcript.trimStart().startsWith(SCRIPTED_ASK_FENCE);
      const continues = params.threadId !== undefined && scripted.has(params.threadId);
      if (!opens && !continues) return inner.deliver(params);
      const { onProgress, ...quiet } = params;
      const delivery = await inner.deliver(quiet);
      scripted.add(delivery.ref);
      const replyText = opens
        ? `One decision before I go on.\n\n${params.transcript.trim()}`
        : `Understood: ${params.transcript.trim().replaceAll("\n", " \u2014 ")}. I will take it from here.`;
      onProgress?.({ type: "text", delta: replyText });
      return { ...delivery, replyText };
    },
  };
}

const DEFAULT_SUMMARY: Summary = { headline: "Headline", detail: "Detail", spoken: "Spoken." };

export const DEFAULT_TITLE = "Fake title";
const DEFAULT_GIST = "Gist.";

/** `failWith` fails `summarize`, `gistFailWith` fails `gist`; `gistCalls` records `gist`. */
export function fakeSummarizer(
  options: Options<Summarization> & {
    gist?: string;
    gistFailWith?: Error;
    title?: string;
    titleFailWith?: Error;
  } = {},
): Summarizer &
  Calls<Parameters<Summarizer["summarize"]>[0]> & {
    gistCalls: Parameters<Summarizer["gist"]>[0][];
    titleCalls: Parameters<Summarizer["title"]>[0][];
  } {
  const calls: Parameters<Summarizer["summarize"]>[0][] = [];
  const gistCalls: Parameters<Summarizer["gist"]>[0][] = [];
  const titleCalls: Parameters<Summarizer["title"]>[0][] = [];
  return {
    calls,
    gistCalls,
    titleCalls,
    async summarize(params) {
      calls.push(params);
      if (options.failWith) throw options.failWith;
      return { summary: DEFAULT_SUMMARY, ...options.result };
    },
    async gist(params) {
      gistCalls.push(params);
      if (options.gistFailWith) throw options.gistFailWith;
      return options.gist ?? DEFAULT_GIST;
    },
    async title(params) {
      titleCalls.push(params);
      if (options.titleFailWith) throw options.titleFailWith;
      return options.title ?? DEFAULT_TITLE;
    },
  };
}

/** `calls` records `notify`, `phaseCalls` `phase`, `announceCalls` `announce`; `failWith` fails `notify` only. */
export function fakeNotifier(options: { failWith?: Error } = {}): Notifier &
  Calls<Parameters<Notifier["notify"]>[0]> & {
    phaseCalls: Parameters<Notifier["phase"]>[0][];
    announceCalls: Parameters<Notifier["announce"]>[0][];
    postCalls: Parameters<Notifier["post"]>[0][];
    askAlerts: Parameters<Notifier["askAlert"]>[0][];
    askClosings: Parameters<Notifier["askClosed"]>[0][];
  } {
  const calls: Parameters<Notifier["notify"]>[0][] = [];
  const phaseCalls: Parameters<Notifier["phase"]>[0][] = [];
  const announceCalls: Parameters<Notifier["announce"]>[0][] = [];
  const postCalls: Parameters<Notifier["post"]>[0][] = [];
  const askAlerts: Parameters<Notifier["askAlert"]>[0][] = [];
  const askClosings: Parameters<Notifier["askClosed"]>[0][] = [];
  return {
    calls,
    phaseCalls,
    announceCalls,
    postCalls,
    askAlerts,
    askClosings,
    async notify(params) {
      calls.push(params);
      if (options.failWith) throw options.failWith;
    },
    async phase(params) {
      phaseCalls.push(params);
    },
    async announce(params) {
      announceCalls.push(params);
      return { delivered: 0 };
    },
    async post(params) {
      postCalls.push(params);
      return { delivered: 0 };
    },
    async askAlert(params) {
      askAlerts.push(params);
      return { delivered: 0 };
    },
    async askClosed(params) {
      askClosings.push(params);
      return { delivered: 0 };
    },
  };
}

/** Records every send; `results` are consumed in order, then sends succeed. */
export function fakeApnsTransport(
  options: { results?: ApnsResult[] } = {},
): ApnsTransport & Calls<Parameters<ApnsTransport["send"]>[0]> {
  const calls: Parameters<ApnsTransport["send"]>[0][] = [];
  const results = [...(options.results ?? [])];
  return {
    calls,
    async send(params) {
      calls.push(params);
      return results.shift() ?? { ok: true };
    },
  };
}

export function fakeCombiner(
  options: { bytes?: Uint8Array; failWith?: Error } = {},
): AudioCombiner & Calls<string[]> {
  const calls: string[][] = [];
  return {
    calls,
    async combine(segmentPaths) {
      calls.push(segmentPaths);
      if (options.failWith) throw options.failWith;
      return options.bytes ?? new Uint8Array(Array.from({ length: 100 }, (_, i) => i));
    },
  };
}

export function fakeSpeaker(
  options: Options<Speech> = {},
): Speaker & Calls<Parameters<Speaker["speak"]>[0]> {
  const calls: Parameters<Speaker["speak"]>[0][] = [];
  return {
    calls,
    async speak(params) {
      calls.push(params);
      if (options.failWith) throw options.failWith;
      return { bytes: new TextEncoder().encode(`mp3:${params.text}`), ...options.result };
    },
  };
}

/** In-memory cache keyed by memo id and variant (`<id>` or `<id>/<variant>`); one entry each, replaced when the text changes. */
export function fakeSpeechCache(): SpeechCache & { entries: Map<string, unknown> } {
  const entries = new Map<string, { text: string; bytes: Uint8Array }>();
  const keyOf = (memoId: string, variant: string | undefined) =>
    variant ? `${memoId}/${variant}` : memoId;
  return {
    entries,
    async get({ memoId, variant, text }) {
      const entry = entries.get(keyOf(memoId, variant));
      return entry?.text === text ? entry.bytes : null;
    },
    async put({ memoId, variant, text, bytes }) {
      entries.set(keyOf(memoId, variant), { text, bytes });
    },
    async remove(memoId) {
      for (const key of entries.keys()) {
        if (key === memoId || key.startsWith(`${memoId}/`)) entries.delete(key);
      }
    },
  };
}

const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const encoder = new TextEncoder();

/**
 * Renders every source to a tiny SVG naming the scheme and source, plus a PNG-signed body; a source that contains
 * `failOn` (default: any source with the word "unrenderable") throws like a diagram the real renderer rejects.
 */
export function fakeDiagramRenderer(
  options: { failOn?: string; result?: Partial<RenderedDiagram> } = {},
): DiagramRenderer & Calls<string> {
  const calls: string[] = [];
  const failOn = options.failOn ?? "unrenderable";
  return {
    calls,
    async render(source) {
      calls.push(source);
      if (source.includes(failOn)) throw new Error("fake diagram renderer: cannot render");
      const scheme = (name: "light" | "dark") => ({
        svg: `<svg xmlns="http://www.w3.org/2000/svg" data-scheme="${name}"><desc>${source.length}</desc></svg>`,
        png: new Uint8Array([...PNG_SIGNATURE, ...encoder.encode(`${name}:${source}`)]),
      });
      return {
        width: 120,
        height: 60,
        light: scheme("light"),
        dark: scheme("dark"),
        ...options.result,
      };
    },
  };
}

/** Time that moves only by `advance`, which runs the waits that fall due, in order, each at its own time. */
export function fakeTimer(): Timer & { advance(ms: number): void } {
  let now = 0;
  const waits = new Set<{ due: number; fn: () => void }>();
  return {
    now: () => now,
    after(ms, fn) {
      const wait = { due: now + ms, fn };
      waits.add(wait);
      return () => void waits.delete(wait);
    },
    advance(ms) {
      const end = now + ms;
      for (;;) {
        const [next] = [...waits].filter((w) => w.due <= end).toSorted((a, b) => a.due - b.due);
        if (!next) break;
        waits.delete(next);
        now = next.due;
        next.fn();
      }
      now = end;
    },
  };
}

/** In-memory asset files keyed `<memo id>/<asset id>`. */
/** In-memory images; `clock` (default the system's) says when a file was stored, for the sweep's grace period. */
export function fakeImageStore(
  clock?: Clock,
): ImageStore & { files: Map<string, StoredImage & { storedAt: number; referenced: boolean }> } {
  const files = new Map<string, StoredImage & { storedAt: number; referenced: boolean }>();
  const now = () => (clock ? clock.now().getTime() : Date.now());
  return {
    files,
    async put({ id, type, bytes }) {
      files.set(id, { type, bytes, storedAt: now(), referenced: false });
    },
    async get(id) {
      const file = files.get(id);
      return file ? { type: file.type, bytes: file.bytes } : null;
    },
    async touch(id) {
      const file = files.get(id);
      if (!file) return false;
      file.storedAt = now();
      file.referenced = false;
      return true;
    },
    async markReferenced(id) {
      const file = files.get(id);
      if (file) file.referenced = true;
    },
    async list() {
      return [...files].map(([id, { storedAt, referenced }]) => ({ id, storedAt, referenced }));
    },
    async remove(id) {
      files.delete(id);
    },
  };
}

/**
 * Stores what it is given: a PNG or JPEG as it is (its size read from the header), a WebP as a 1x1 JPEG label. Records every
 * call; the real re-encode is `adapters/image-ffmpeg.ts`'s and has its own tests.
 */
export function fakeImageNormalizer(
  options: { failWith?: Error } = {},
): ImageNormalizer & Calls<Uint8Array> {
  const calls: Uint8Array[] = [];
  return {
    calls,
    async normalize(bytes) {
      calls.push(bytes);
      if (options.failWith) throw options.failWith;
      const sniffed = sniffImageType(bytes);
      const type: ImageType = sniffed === "image/png" ? "image/png" : "image/jpeg";
      const size = sniffed === "image/webp" ? null : imageSize(bytes, type);
      return { type, bytes, width: size?.width ?? 1, height: size?.height ?? 1 };
    },
  };
}

export function fakeAssetStore(): AssetStore & { files: Map<string, Uint8Array> } {
  const files = new Map<string, Uint8Array>();
  // A memo's directory changes when a file is added or deleted (the file system's mtime); a counter stands in for the clock.
  const changed = new Map<string, number>();
  let tick = 0;
  const touch = (memoId: string) => changed.set(memoId, ++tick);
  return {
    files,
    async put({ memoId, assetId, bytes }) {
      files.set(`${memoId}/${assetId}`, bytes);
      touch(memoId);
    },
    async read({ memoId, assetId }) {
      return files.get(`${memoId}/${assetId}`) ?? null;
    },
    async remove({ memoId, assetIds }) {
      for (const assetId of assetIds) if (files.delete(`${memoId}/${assetId}`)) touch(memoId);
    },
    async listMemos() {
      const memos = new Set([...files.keys()].map((key) => key.split("/")[0] as string));
      return [...memos].sort((a, b) => (changed.get(b) ?? 0) - (changed.get(a) ?? 0));
    },
    async list(memoId) {
      return [...files.keys()]
        .filter((key) => key.startsWith(`${memoId}/`))
        .map((key) => key.slice(memoId.length + 1));
    },
    async prune({ memoId, keep }) {
      for (const key of files.keys()) {
        if (key.startsWith(`${memoId}/`) && !keep.has(key.slice(memoId.length + 1))) {
          files.delete(key);
          touch(memoId);
        }
      }
    },
    async removeAll(memoId) {
      for (const key of files.keys()) if (key.startsWith(`${memoId}/`)) files.delete(key);
      changed.delete(memoId);
    },
  };
}

export interface FakeFactoryChat extends FactoryChat {
  /** The deliveries asked for, in order. */
  said: Parameters<FactoryChat["say"]>[0][];
}

/**
 * An in-memory `FactoryChat`: a memo is one message however often it is said, a new chat of a product takes the next number. The
 * first calls throw `failures` in turn.
 */
export function fakeFactoryChat(options: { failures?: Error[] } = {}): FakeFactoryChat {
  const failures = [...(options.failures ?? [])];
  const said: FakeFactoryChat["said"] = [];
  const stored = new Map<string, ChatDelivery>();
  return {
    said,
    async say(params) {
      said.push(params);
      const failure = failures.shift();
      if (failure) throw failure;
      const { memoId, to } = params;
      const known = stored.get(memoId);
      if (known) return known;
      const number = "chat" in to ? to.chat : 100 + stored.size;
      const delivery = {
        number,
        message: stored.size + 1,
        title: "product" in to ? `A new chat of ${to.product}` : `Chat ${number}`,
        url: `https://console.example/chats/${number}`,
      };
      stored.set(memoId, delivery);
      return delivery;
    },
  };
}

export interface FakeFactoryArtifacts extends FactoryArtifacts {
  /** The ids read, in order. */
  reads: string[];
}

/** An in-memory `FactoryArtifacts`: answers the title given for an id, null for any other. */
export function fakeFactoryArtifacts(titles: Record<string, string> = {}): FakeFactoryArtifacts {
  const reads: string[] = [];
  return {
    reads,
    async title(id) {
      reads.push(id);
      return titles[id] ?? null;
    },
  };
}

/** What the fake live door's scripted call says (`make e2e`): the owner asks one question and the voice model delegates it. */
export const FAKE_CALL_QUESTION = "Wie ist der Stand der Fabrik?";
export const FAKE_CALL_SCRIPT: readonly LiveEvent[] = [
  { type: "session.input_transcript.delta", delta: FAKE_CALL_QUESTION, start_ms: 0, end_ms: 1800 },
  {
    type: "session.delegation.created",
    delegation: { id: "deleg_fake_1", type: "delegation", target: "client" },
    offset_ms: 1900,
  },
];

export interface FakeLiveDoor extends LiveDoor {
  /** The sessions created, in order. */
  created: { transport: LiveTransport; instructions: string }[];
  /** What the server sent over the sideband, in order. */
  sent: LiveEvent[];
  /** The ids closed through `close`. */
  closed: string[];
  /** The provider says `event` on the attached sideband (nothing when none is attached). */
  emit(event: LiveEvent): void;
  /** The sideband goes away without the server asking. */
  dropSideband(): void;
  attached(): boolean;
}

/**
 * Stands for the audio door's live routes: a session is `live_fake_<n>`; `script` is what the provider says once the sideband is
 * attached (`gapMs` apart); like the door's loopback, commentary the server sends comes back as the model's speech. `closeSeconds` is the
 * length the door reports on close. `failCreate` and `failAttach` make that call throw.
 */
export function fakeLiveDoor(
  options: {
    script?: readonly LiveEvent[];
    gapMs?: number;
    echo?: boolean;
    closeSeconds?: number | null;
    failCreate?: LiveDoorError;
    failAttach?: LiveDoorError;
  } = {},
): FakeLiveDoor {
  const { script = [], gapMs = 5, echo = true } = options;
  let sessions = 0;
  let handlers: SidebandHandlers | null = null;
  const door: FakeLiveDoor = {
    created: [],
    sent: [],
    closed: [],
    async create(params) {
      if (options.failCreate) throw options.failCreate;
      door.created.push(params);
      sessions += 1;
      return {
        id: `live_fake_${sessions}`,
        answer: params.transport.type === "webrtc" ? "v=0 fake-answer" : null,
        maxSeconds: 1800,
        idleSeconds: 180,
        attachPath: null,
        runId: `run_fake_${sessions}`,
      } satisfies LiveSession;
    },
    async attach(_session, given) {
      if (options.failAttach) throw options.failAttach;
      handlers = given;
      const timers = script.map((event, i) => setTimeout(() => door.emit(event), gapMs * (i + 1)));
      return {
        send(event) {
          door.sent.push(event);
          if (echo && event.type === "session.commentary.append") {
            const delta = typeof event["content"] === "string" ? event["content"] : "";
            setTimeout(() => door.emit({ type: "session.output_transcript.delta", delta }), 0);
          }
        },
        close() {
          for (const timer of timers) clearTimeout(timer);
          handlers = null;
        },
      };
    },
    async close(id) {
      door.closed.push(id);
      return {
        reason: "client",
        seconds: options.closeSeconds ?? null,
        costUsd: null,
      } satisfies LiveClosed;
    },
    emit(event) {
      handlers?.onEvent(event);
    },
    dropSideband() {
      const lost = handlers;
      handlers = null;
      lost?.onClose();
    },
    attached: () => handlers !== null,
  };
  return door;
}
