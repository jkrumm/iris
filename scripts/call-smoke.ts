#!/usr/bin/env bun
/**
 * Call smoke (mini only): boots a second iris-server on a free port with a temp data dir, the real audio door and the real Hermes, starts a
 * call, lets the door's loopback replay its recorded German question (`x-agw-live-loopback`: the door replays provider events, so no
 * provider and no spend), waits until the question has become a Hermes turn of the call's conversation and its result has reached the
 * voice model, hangs up and prints the transcript, the Hermes reply and the length.
 *
 *   make smoke-call        (runs under `secrets-run` with the repo's templates, like launch.sh)
 *   make smoke-call LIVE=1
 *
 * The replay proves the door's create, attach, close and the whole path behind the sideband, not a model hearing speech. Exit 0 only when
 * the voice model got a Hermes result and the conversation holds the call, the turn and the reply.
 *
 * `--live --interrupt` (`make smoke-call LIVE=1 INTERRUPT=1`) instead counts how often the voice speaks over a caller who pauses, or before a result is there (see the scenarios
 * below; `SMOKE_INTERRUPT_RUNS` sets the rounds of three calls, `SMOKE_FOLLOWUP_RUNS` adds calls of four requests in a row that
 * print, per request, the delegation's timing and anything said before its result), then asks a greeting and a general question and hands over a made-up
 * list of five.
 *
 * `--live` opens a real session instead (it costs money) over a websocket, through `call-tap.ts`: three generated German questions go in
 * as audio (tomorrow's calendar, a day a week away, small talk) and the seconds to the spoken answers are printed, with the split of the
 * Hermes one and the appointments to compare by eye. Then five calls say one sentence with a 1.5 s pause in its middle: the voice says
 * nothing into the pause and each becomes one Hermes turn with both halves (`SMOKE_PAUSE_RUNS` sets the count). Exit 0 only when tomorrow was answered with no Hermes turn, the other day became
 * one turn holding the whole question and its answer was spoken, the small talk made no turn and the call ended with reason `client`.
 */
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { resultCommentary } from "../server/src/call/call.js";
import { createCallTap, type CallTap, type Span } from "./call-tap.js";

const LIVE = process.argv.includes("--live");
const TOMORROW_QUESTION = "Was steht morgen in meinem Kalender, und wann beginnt der erste Termin?";
const LATER_QUESTION = "Und was steht heute in einer Woche in meinem Kalender?";
/** The words the other day's turn must hold, the last one the question's last. */
const LATER_WORDS = ["woche", "kalender"];
const SMALL_TALK = "Sag mal, wie viele Beine hat eigentlich eine Spinne?";
/** One sentence with a pause to think in its middle: the voice says nothing into it, and Hermes gets one task with both halves. */
const HALVES = [
  "Schau erst mal bitte jetzt in die Software-Factory, was denn",
  "wie viele Issues haben wir denn noch gequeued?",
] as const;
/** The words the sentence's one task must hold: the first half's and the second's. */
const HALF_WORDS = ["schau", "issues"];
const PAUSE_MS = 1_500;
const PAUSE_RUNS = Number(process.env["SMOKE_PAUSE_RUNS"] ?? 5);
/** A second delegation of the same sentence has shown itself this long after its turn's reply. */
const SETTLED_MS = 8_000;
/** Samples this quiet at either end of generated speech are not part of the sentence. */
const SILENT = 500;
/** The voice is done when it has been quiet this long. */
const QUIET_MS = 6_000;

const ROOT = dirname(import.meta.dir);
const WAIT_MS = Number(process.env["SMOKE_WAIT"] ?? 300) * 1000;
const HEALTH_DEADLINE_MS = 30_000;
const TAIL_LINES = 40;
const TOKEN = `smoke-${crypto.randomUUID()}`;

const out = (line: string) => process.stdout.write(`${line}\n`);
const output: string[] = [];
let server: Bun.Subprocess | undefined;
let tap: CallTap | undefined;
let dataDir: string | undefined;

function fail(message: string): never {
  throw new Error(message);
}

function freePort(): number {
  const listener = Bun.serve({ port: 0, fetch: () => new Response() });
  const port = listener.port;
  void listener.stop(true);
  return port ?? fail("no free port");
}

/** The `iris=` line of the door's caller-token file, as launch.sh reads it. */
async function doorToken(): Promise<string> {
  const file = join(homedir(), ".agent-workflows/data/door-tokens");
  const text = await readFile(file, "utf8").catch(() => fail(`${file} is not readable`));
  const line = text.split("\n").find((l) => l.startsWith("iris="));
  const token = line?.slice("iris=".length).replace(/\s/g, "");
  return token || fail("no iris= line in the door's token file");
}

async function capture(stream: ReadableStream<Uint8Array>) {
  for await (const chunk of stream) output.push(new TextDecoder().decode(chunk));
}

async function main() {
  if (process.argv.includes("--interrupt") && !LIVE) {
    fail("--interrupt needs a real session: make smoke-call LIVE=1 INTERRUPT=1");
  }
  const hermes =
    process.env["HERMES_URL"] ??
    (process.env["HERMES_HOST"] && process.env["HERMES_PORT"]
      ? `http://${process.env["HERMES_HOST"]}:${process.env["HERMES_PORT"]}`
      : fail(
          "HERMES_URL (or HERMES_HOST and HERMES_PORT) is not set: run it through make smoke-call",
        ));
  const door = process.env["AUDIO_DOOR_URL"] || "http://127.0.0.1:7792/v1";
  const token = await doorToken();
  if (LIVE) tap = createCallTap({ door, token });
  dataDir = await mkdtemp(join(tmpdir(), "iris-call-smoke-"));
  const port = freePort();
  const base = `http://127.0.0.1:${port}`;
  server = Bun.spawn(["bun", "server/src/index.ts"], {
    cwd: ROOT,
    stdout: "pipe",
    stderr: "pipe",
    env: {
      ...process.env,
      PORT: String(port),
      HOST: "127.0.0.1",
      IRIS_DATA: dataDir,
      IRIS_DEVICE_TOKENS: `${TOKEN}=smoke-call`,
      AUDIO_DOOR_URL: tap?.url ?? door,
      AUDIO_DOOR_TOKEN: token,
      AUDIO_DOOR_LIVE_LOOPBACK: LIVE ? "" : "1",
      HERMES_URL: hermes,
      // A smoke sends no push and exports no telemetry.
      APNS_KEY_P8: "",
      APNS_KEY_ID: "",
      APNS_TEAM_ID: "",
      APNS_TOPIC: "",
      OTEL_EXPORTER_OTLP_ENDPOINT: "",
      IRIS_FAKES: "",
      IRIS_CALLS: "on",
    },
  });
  void capture(server.stdout as ReadableStream<Uint8Array>);
  void capture(server.stderr as ReadableStream<Uint8Array>);

  const api = (path: string, init: RequestInit = {}) =>
    fetch(`${base}/v1${path}`, {
      ...init,
      headers: { authorization: `Bearer ${TOKEN}`, "content-type": "application/json" },
    });

  const healthy = Date.now() + HEALTH_DEADLINE_MS;
  for (;;) {
    if (server.exitCode !== null) fail(`the server exited ${server.exitCode} during boot`);
    const res = await fetch(`${base}/health`).catch(() => null);
    if (res?.ok) {
      const body = (await res.json()) as { degraded: string[] };
      if (body.degraded.includes("calls"))
        fail("/health lists calls as degraded: the audio door is not configured");
      if (body.degraded.includes("act"))
        fail("/health lists act as degraded: Hermes is not configured");
      break;
    }
    if (Date.now() > healthy)
      fail(`the server was not healthy within ${HEALTH_DEADLINE_MS / 1000} s`);
    await Bun.sleep(200);
  }

  if (!tap) return replayCall(api);
  if (process.argv.includes("--interrupt")) return interruptCalls(api, tap);
  await liveCall(api, tap);
  await pauseCalls(api, tap);
}

// ── Talking over the caller ──────────────────────────────────────────────────

/** Made-up sentences with the pauses after each part. Every request only reads: Hermes is the real one. */
interface Said {
  parts: readonly string[];
  pauses: readonly number[];
}
/** The second request comes while the first one's task runs. */
const LOOKUP: Said = {
  parts: ["Schau bitte mal in die Software-Factory, was denn", "wie viele Issues warten gerade?"],
  pauses: [1_500],
};
const ADDED: Said = {
  parts: [
    "Und ähm",
    "ich wollte außerdem noch wissen, was",
    "diese Woche für Iris fertig geworden ist.",
  ],
  pauses: [2_000, 3_000],
};
/** Thinking aloud in statements, the request last. */
const THINKING: Said = {
  parts: [
    "Hmm, ja, ich weiß nicht, ob wir die alten Aufnahmen nicht doch behalten wollen",
    "falls irgendwann bessere Modelle kommen.",
    "Und dann sollten wir vielleicht, ähm",
    "das mal in Ruhe angehen. Schau bitte nach, was in der Software-Factory gerade auf mich wartet.",
  ],
  pauses: [2_500, 3_000, 4_000],
};
/** Whole sentences about five seconds apart. */
const SENTENCES: Said = {
  parts: [
    "Ich wollte mal über die Urlaubsplanung für den Sommer reden.",
    "Letztes Jahr war das alles ziemlich kurzfristig.",
    "Und dieses Mal hätte ich gern früher Klarheit, also",
    "schau bitte mal nach, was im Juli schon in meinem Kalender steht.",
  ],
  pauses: [5_000, 6_000, 5_000],
};
/** Plain whole questions, each asked once the one before it was answered aloud. */
const FOLLOWUPS: readonly Said[] = [
  { parts: ["Wie viele Issues warten gerade in der Software-Factory?"], pauses: [] },
  { parts: ["Was ist diese Woche für Iris fertig geworden?"], pauses: [] },
  { parts: [LATER_QUESTION], pauses: [] },
  { parts: ["Und welche Aufgaben sind heute noch offen?"], pauses: [] },
];
const FOLLOWUP_CALLS = Number(process.env["SMOKE_FOLLOWUP_RUNS"] ?? 0);
const GREETING: Said = { parts: ["Hallo, na, alles gut?"], pauses: [] };
const GENERAL: Said = { parts: [SMALL_TALK], pauses: [] };
const LISTING: Said = {
  parts: ["Schau bitte in meinen Aufgaben nach, welche Projekte gerade offen sind."],
  pauses: [],
};
const LIST_ITEMS = ["Gartenzaun", "Steuerordner", "Fahrradkeller", "Balkonlampe", "Kellerregal"];
const LIST_RESULT = `Es stehen fünf Projekte an: ${LIST_ITEMS.join(", ")}.`;

const INTERRUPT_RUNS = Number(process.env["SMOKE_INTERRUPT_RUNS"] ?? 4);
/** Audible parts of the voice closer than this are one start. */
const VOICE_GAP_MS = 700;
/** States in which a memo's reply is there or never will be. */
const DONE = new Set(["acted", "summarized", "notified", "failed"]);
/** A call has settled when nothing was said, handed over or finished for this long. */
const SETTLE_MS = 8_000;
const NO_RESULT_MS = 45_000;

type Audio = { audio: readonly Uint8Array[]; pauses: readonly number[] };

/** One call: the sentences said into it, and what the voice did around them. */
async function observedCall(api: Api, line: CallTap) {
  const call = await startCall(api);
  const readThread = () => read<Thread>(api, `/threads/${call.conversationId}`);
  const begun = Date.now();
  const parts: Span[] = [];
  const turns: Span[] = [];
  const events = (type: string, from = begun) =>
    line.events.filter((e) => e.type === type && e.at >= from);
  const commentary = () => events("session.commentary.append");
  const heardVoice = () => line.voice.filter((v) => v.to >= begun);
  await Bun.sleep(1_000);

  const say = async ({ audio, pauses }: Audio) => {
    const turn = { from: Date.now(), to: 0 };
    for (const [i, part] of audio.entries()) {
      const from = Date.now();
      turn.to = await line.say(part);
      parts.push({ from, to: turn.to });
      const pause = pauses[i];
      if (pause !== undefined) await Bun.sleep(pause);
    }
    turns.push(turn);
    return turn;
  };
  /** Waits for the call to be quiet; with `result`, first for a result handed to the voice since that time. */
  const settled = async (result?: number) => {
    let doneAt = Date.now();
    await until("quiet call", async () => {
      const memos = (await readThread()).memos;
      if (memos.some((m) => !DONE.has(m.state))) doneAt = Date.now();
      // A request the voice answered itself, or lost, gets no result: give up on one rather than wait out the run.
      if (
        result !== undefined &&
        events("session.commentary.append", result).length === 0 &&
        Date.now() - doneAt < NO_RESULT_MS
      ) {
        return undefined;
      }
      const last = Math.max(
        doneAt,
        turns.at(-1)?.to ?? 0,
        commentary().at(-1)?.at ?? 0,
        heardVoice().at(-1)?.to ?? 0,
      );
      return Date.now() - last > SETTLE_MS ? true : undefined;
    });
  };

  const end = async () => {
    const tasks = (await readThread()).messages.filter(
      (m) => m.role === "user" && m.memoId !== call.id,
    );
    const ended = await api(`/calls/${call.id}/end`, { method: "POST" });
    const record = (await ended.json()) as Detail["call"];
    const timing = await printTiming(api, call.id);

    const runs: Span[] = [];
    for (const v of heardVoice()) {
      const run = runs.at(-1);
      if (run && v.from - run.to < VOICE_GAP_MS) run.to = v.to;
      else runs.push({ ...v });
    }
    const words = (from: number, to: number) =>
      events("session.output_transcript.delta", from)
        .filter((e) => e.at < to)
        .map((e) => e.delta)
        .join("")
        .trim();
    const overlapMs = parts.reduce(
      (sum, p) =>
        sum +
        heardVoice().reduce(
          (ms, v) => ms + Math.max(0, Math.min(p.to, v.to) - Math.max(p.from, v.from)),
          0,
        ),
      0,
    );
    const inTurn = runs.filter((r) => turns.some((t) => r.from > t.from && r.from < t.to));
    // A start nothing asked for: the last thing before it was the caller and not a result.
    const unasked = runs.filter((r) => {
      const said = Math.max(0, ...parts.filter((p) => p.from < r.from).map((p) => p.from));
      const handed = Math.max(
        0,
        ...commentary()
          .filter((e) => e.at < r.from)
          .map((e) => e.at),
      );
      return said > handed;
    });
    const unspoken = commentary().filter((e) => !runs.some((r) => r.to > e.at + 300)).length;

    out(
      `heard: ${events("session.input_transcript.delta")
        .map((e) => e.delta)
        .join("")}`,
    );
    for (const t of tasks) out(`task:  ${t.content}`);
    for (const e of commentary()) out(`told:  ${e.content.slice(0, 160)}`);
    for (const e of events("error")) out(`error: ${e.content}`);
    out(`voice: ${words(begun, Number.POSITIVE_INFINITY).slice(0, 900)}`);
    for (const r of unasked) {
      const where = inTurn.includes(r) ? "in his turn" : "after his turn";
      out(`unasked start ${where}: ${words(r.from - 300, r.to + 300)}`);
    }
    return {
      runs,
      turns,
      commentary: commentary(),
      words,
      tasks: tasks.length,
      reason: record.reason,
      overlapMs: Math.round(overlapMs),
      inTurn: inTurn.length,
      talkOvers: timing?.talkOvers,
      unasked: unasked.length,
      unspoken,
    };
  };

  /**
   * The events between the end of each request and its result: when the delegation came, when the empty append that cancels the
   * acknowledgement left and where the provider placed it, and what the voice said before the result. Returns the words said there.
   */
  const timeline = () => {
    const early: string[] = [];
    for (const [i, turn] of turns.entries()) {
      const next = turns[i + 1]?.from ?? Number.POSITIVE_INFINITY;
      const handed = commentary().find((e) => e.at > turn.to && e.at < next)?.at ?? next;
      const at = (t: number | undefined) => (t === undefined ? "-" : seconds(t - turn.to));
      const between = (type: string) =>
        events(type, turn.from).filter((e) => e.at < Math.min(handed, next));
      const words = between("session.output_transcript.delta").filter((e) => e.at > turn.to);
      const said = words
        .map((e) => e.delta)
        .join("")
        .trim();
      if (said !== "") early.push(said);
      const clock = between("session.input_transcript.delta").at(-1)?.clock;
      out(
        `request ${i + 1}: his last word at ${clock ?? "-"} ms; result handed ${at(handed === next ? undefined : handed)} s; ` +
          `before it the voice said ${said === "" ? "nothing" : `"${said}" from ${at(words[0]?.at)} s (${words[0]?.clock} ms)`}`,
      );
      for (const e of events("error", turn.from).filter((e) => e.at < next)) {
        out(`  error at ${at(e.at)} s: ${e.content}`);
      }
      for (const d of between("session.delegation.created")) {
        const sent = events("session.thinking.append", d.at).find(
          (e) => e.delegation === d.delegation,
        );
        // The confirmation names no delegation: the first one after the event is the empty append's.
        const placed = events("session.thinking.appended", d.at)[0]?.clock;
        const lag = placed == null || d.clock === null ? "-" : placed - d.clock;
        out(
          `  delegation at ${at(d.at)} s (${d.clock} ms); empty append sent +${sent ? sent.at - d.at : "-"} ms, placed +${lag} ms on the session's clock`,
        );
      }
    }
    return early;
  };

  return { say, settled, end, events, timeline };
}

const seconds = (ms: number) => (ms / 1000).toFixed(1);

async function interruptCalls(api: Api, line: CallTap) {
  const synthesize = async ({ parts, pauses }: Said): Promise<Audio> => ({
    audio: await Promise.all(parts.map(async (p) => trimmed(await line.synthesize(p)))),
    pauses,
  });
  const [lookup, added, question, thinking, sentences, greeting, general, listing] =
    await Promise.all(
      [
        LOOKUP,
        ADDED,
        { parts: [LATER_QUESTION], pauses: [] },
        THINKING,
        SENTENCES,
        GREETING,
        GENERAL,
        LISTING,
      ].map(synthesize),
    );
  if (!lookup || !added || !question || !thinking || !sentences || !greeting) fail("no speech");
  if (!general || !listing) fail("no speech");

  const faults: string[] = [];
  const counts: string[] = [];
  const answers: string[] = [];
  let calls = 0;
  let announced = 0;
  let requests = 0;
  const report = async (
    name: string,
    call: Awaited<ReturnType<typeof observedCall>>,
    expectsTask: boolean,
  ) => {
    const seen = await call.end();
    out(
      `${name}: voice over his speech ${seconds(seen.overlapMs)} s, starts in his turns ${seen.inTurn} (recorded talk-overs ${seen.talkOvers ?? "none"}), unasked starts ${seen.unasked}, results ${seen.commentary.length} (unspoken ${seen.unspoken}), Hermes turns ${seen.tasks}, call ${seen.reason}`,
    );
    if (seen.overlapMs > 0) faults.push(`${name}: spoke over him`);
    if (seen.talkOvers !== seen.inTurn) {
      faults.push(`${name}: recorded ${seen.talkOvers ?? "no"} talk-overs, heard ${seen.inTurn}`);
    }
    if (seen.unspoken > 0) faults.push(`${name}: a result was not spoken`);
    if (seen.reason !== "client") faults.push(`${name}: ended with reason ${seen.reason}`);
    if (expectsTask && seen.commentary.length === 0) faults.push(`${name}: no result`);
    return seen;
  };

  const followups = await Promise.all(FOLLOWUPS.map(synthesize));
  for (let run = 1; run <= FOLLOWUP_CALLS; run++) {
    const name = `followups ${run}`;
    out(`--- ${name} ---`);
    const call = await observedCall(api, line);
    for (const audio of followups) await call.settled((await call.say(audio)).to);
    const early = call.timeline();
    const seen = await report(name, call, true);
    announced += early.length;
    requests += followups.length;
    if (early.length > 0) faults.push(`${name}: spoke before ${early.length} results`);
    if (seen.unasked > 0) faults.push(`${name}: ${seen.unasked} unasked starts`);
  }
  out(
    `followups: ${FOLLOWUP_CALLS} calls, ${requests} requests, ${announced} with words before the result`,
  );

  for (let run = 1; run <= INTERRUPT_RUNS; run++) {
    for (const scenario of ["tasks", "thinking", "sentences"] as const) {
      const name = `${scenario} ${run}`;
      out(`--- ${name} ---`);
      const call = await observedCall(api, line);
      let asked: Span;
      if (scenario === "tasks") {
        const first = await call.say(lookup);
        await until("delegation", () => call.events("session.delegation.created", first.from)[0]);
        await Bun.sleep(2_500);
        await call.say(added);
        await call.settled(first.from);
        // A finished question with no pause: the time to the first word of its result.
        asked = await call.say(question);
      } else {
        asked = await call.say(scenario === "thinking" ? thinking : sentences);
      }
      await call.settled(asked.to);
      call.timeline();
      const seen = await report(name, call, true);
      const handed = seen.commentary.find((e) => e.at > asked.to)?.at;
      // The first word as the transcript gives it, so the figure compares with an earlier run's.
      const spoken = handed && call.events("session.output_transcript.delta", handed)[0];
      if (handed && spoken) {
        const line = `${name}: result handed ${seconds(handed - asked.to)} s and spoken ${seconds(spoken.at - asked.to)} s after the end of the request`;
        out(line);
        if (scenario === "tasks") answers.push(seconds(spoken.at - asked.to));
      }
      calls++;
      counts.push(`${seen.inTurn}/${seen.unasked}`);
      if (seen.unasked > 0) faults.push(`${name}: ${seen.unasked} unasked starts`);
    }
  }

  out(`--- greeting and general question ---`);
  const talk = await observedCall(api, line);
  for (const audio of [greeting, general]) {
    await talk.say(audio);
    await talk.settled();
  }
  const talked = await report("talk", talk, false);
  if (talked.tasks !== 0) faults.push("talk: a Hermes turn");
  if (talked.turns.some((t) => !talked.runs.some((r) => r.from > t.to))) {
    faults.push("talk: not answered");
  }

  out(`--- a made-up result with five items ---`);
  line.replaceResult(LIST_RESULT);
  const list = await observedCall(api, line);
  const asked = await list.say(listing);
  await list.settled(asked.to);
  const listed = await report("list", list, true);
  line.replaceResult(undefined);
  const said = listed.words(listed.commentary[0]?.at ?? 0, Number.POSITIVE_INFINITY);
  const missing = LIST_ITEMS.filter((item) => !said.includes(item));
  out(`list: ${LIST_ITEMS.length - missing.length} of ${LIST_ITEMS.length} items spoken`);
  if (missing.length > 0) faults.push(`list: lacks ${missing.join(", ")}`);

  out(`session create: delegation ${JSON.stringify(line.creates.at(-1)?.["delegation"])}`);
  out(`interrupt calls: ${calls}, starts in his turns/unasked per call ${counts.join(" ")}`);
  out(`finished question, end to first word: ${answers.join(", ")} s`);
  if (faults.length > 0) fail(faults.join("; "));
  out("interrupt smoke ok");
}

type Api = (path: string, init?: RequestInit) => Promise<Response>;
interface Call {
  id: string;
  conversationId: string;
  limits: unknown;
}
interface Detail {
  call: { state: string; seconds: number | null; reason: string | null };
  messages: { role: string; content: string }[];
}
interface Thread {
  memos: { kind?: string; state: string; summary: { headline: string } | null; mode: string }[];
  messages: { role: string; content: string; memoId: string }[];
}
const read = async <T>(api: Api, path: string) => (await (await api(path)).json()) as T;

/** The figures the ended call recorded of itself. */
async function printTiming(api: Api, callId: string) {
  const { timing } = await read<{ timing?: { talkOvers: number } }>(api, `/calls/${callId}`);
  out(`timing: ${timing === undefined ? "none recorded" : JSON.stringify(timing)}`);
  return timing;
}

async function startCall(api: Api): Promise<Call> {
  const res = await api("/calls", {
    method: "POST",
    body: JSON.stringify({ transport: { type: "websocket" }, language: "de" }),
  });
  if (res.status !== 201) fail(`POST /calls answered ${res.status}: ${await res.text()}`);
  const call = (await res.json()) as Call;
  out(`call ${call.id} started (door caps ${JSON.stringify(call.limits)})`);
  return call;
}

async function replayCall(api: Api) {
  const startedAt = Date.now();
  const call = await startCall(api);
  const readDetail = () => read<Detail>(api, `/calls/${call.id}`);
  const readThread = () => read<Thread>(api, `/threads/${call.conversationId}`);

  // Done when Hermes's turn has its reply in the conversation and the voice model was handed its spoken part (everything before the
  // first fence): a progress line the voice model says aloud is not the result.
  const deadline = Date.now() + WAIT_MS;
  let detail: Detail;
  let hermesReply = "";
  for (;;) {
    detail = await readDetail();
    const turn = (await readThread()).messages.find(
      (m) => m.role === "assistant" && m.memoId !== call.id,
    );
    if (turn) {
      hermesReply = turn.content;
      const spoken = (hermesReply.split(/^```/m)[0] ?? "").replace(/\s+/g, " ").trim();
      const needle = spoken === "" ? "Gespräch" : spoken.slice(0, 40);
      if (detail.messages.some((m) => m.role === "voice" && m.content.includes(needle))) break;
    }
    if (detail.call.state !== "live")
      fail(`the call ended (${detail.call.reason}) before Hermes's result reached the voice model`);
    if (Date.now() > deadline) fail(`no Hermes result within ${WAIT_MS / 1000} s`);
    await Bun.sleep(500);
  }
  const turnSeconds = Math.round((Date.now() - startedAt) / 100) / 10;

  const ended = await api(`/calls/${call.id}/end`, { method: "POST" });
  const record = (await ended.json()) as Detail["call"];
  await printTiming(api, call.id);
  const thread = await readThread();

  out(
    `--- the call (${record.state}, ${record.reason}, ${record.seconds} s; result after ${turnSeconds} s) ---`,
  );
  for (const message of detail.messages)
    out(`${message.role.padEnd(5)} ${message.content.slice(0, 300)}`);
  out(`--- Hermes's reply, whole (${hermesReply.length} characters) ---`);
  out(hermesReply.slice(0, 600));
  out("--- the conversation afterwards ---");
  for (const message of thread.messages)
    out(`${message.role.padEnd(9)} ${message.content.slice(0, 300).replaceAll("\n", " ")}`);
  const entry = thread.memos.find((m) => m.kind === "call");
  out(`entry: ${entry?.summary?.headline ?? "none"}; memos: ${thread.memos.length}`);

  const asked = detail.messages.find((m) => m.role === "owner");
  const reply = thread.messages.find((m) => m.role === "assistant" && m.memoId !== call.id);
  if (!asked) fail("the call stored no question of the caller");
  // "Anruf, m:ss Min." or, once made, its title: the title is not waited for.
  if (!entry?.summary?.headline) fail("the call is not one entry with a headline");
  if (
    !reply ||
    !thread.messages.some(
      (m) => m.role === "user" && m.content === asked.content && m.memoId !== call.id,
    )
  ) {
    fail("the conversation holds no Hermes turn for the question");
  }
  out("call smoke ok");
}

// ── The real session ─────────────────────────────────────────────────────────

async function until<T>(what: string, probe: () => T | undefined | Promise<T | undefined>) {
  const deadline = Date.now() + WAIT_MS;
  for (;;) {
    const found = await probe();
    if (found !== undefined) return found;
    if (Date.now() > deadline) fail(`no ${what} within ${WAIT_MS / 1000} s`);
    await Bun.sleep(200);
  }
}

/** Generated speech without the silence around it, so a pause between two parts is as long as it says. */
function trimmed(pcm: Uint8Array): Uint8Array {
  const view = new DataView(pcm.buffer, pcm.byteOffset, pcm.byteLength);
  const loud = (i: number) => Math.abs(view.getInt16(i * 2, true)) > SILENT;
  let from = 0;
  let to = Math.floor(pcm.byteLength / 2);
  while (from < to && !loud(from)) from++;
  while (to > from && !loud(to - 1)) to--;
  return pcm.subarray(from * 2, to * 2);
}

async function pauseCall(api: Api, line: CallTap, halves: readonly Uint8Array[], run: number) {
  const call = await startCall(api);
  const readThread = () => read<Thread>(api, `/threads/${call.conversationId}`);
  const turns = async () => (await readThread()).messages.filter((m) => m.memoId !== call.id);
  const events = (type: string, from: number, to = Number.POSITIVE_INFINITY) =>
    line.events.filter((e) => e.type === type && e.at > from && e.at < to);
  const words = (from: number, to?: number) =>
    events("session.output_transcript.delta", from, to)
      .map((e) => e.delta)
      .join("")
      .trim();

  await Bun.sleep(1_000);
  const from = Date.now();
  const firstSent = await line.say(halves[0] ?? fail("no first half"));
  await Bun.sleep(PAUSE_MS);
  const resumed = Date.now();
  const asked = await line.say(halves[1] ?? fail("no second half"));
  await until("Hermes reply", async () =>
    (await turns()).some((m) => m.role === "assistant") ? true : undefined,
  );
  await Bun.sleep(SETTLED_MS);

  const tasks = (await turns()).filter((m) => m.role === "user").map((m) => m.content);
  const inPause = words(from, resumed);
  const heard = events("session.input_transcript.delta", from)
    .map((e) => e.delta)
    .join("");
  const firstWord = events("session.output_transcript.delta", asked)[0]?.at;
  const ended = await api(`/calls/${call.id}/end`, { method: "POST" });
  const record = (await ended.json()) as Detail["call"];
  await printTiming(api, call.id);

  out(
    `--- pause run ${run} (pause ${PAUSE_MS / 1000} s after ${((firstSent - from) / 1000).toFixed(1)} s of speech) ---`,
  );
  out(`heard: ${heard}`);
  for (const task of tasks) out(`task:  ${task}`);
  out(`spoken before the sentence went on: ${inPause === "" ? "nothing" : inPause}`);
  out(`voice: ${words(resumed).slice(0, 300)}`);
  out(
    `Hermes turns: ${tasks.length}; delegations: ${events("session.delegation.created", from).length}; first word after ${firstWord === undefined ? "none" : `${((firstWord - asked) / 1000).toFixed(1)} s`}; call ${record.reason}`,
  );

  const task = tasks[0]?.toLowerCase() ?? "";
  const faults = [
    tasks.length !== 1 && `${tasks.length} Hermes turns`,
    HALF_WORDS.some((word) => !task.includes(word)) && "the task lacks a half",
    inPause !== "" && "the voice spoke in the pause",
    record.reason !== "client" && `ended with reason ${record.reason}`,
  ].filter((fault) => fault !== false);
  return faults.map((fault) => `run ${run}: ${fault}`);
}

async function pauseCalls(api: Api, line: CallTap) {
  const halves = (await Promise.all(HALVES.map((half) => line.synthesize(half)))).map(trimmed);
  const faults: string[] = [];
  for (let run = 1; run <= PAUSE_RUNS; run++) {
    faults.push(...(await pauseCall(api, line, halves, run)));
  }
  const create = line.creates.at(-1);
  out(
    `session create: voice ${String(create?.["voice"])}, speech_eagerness ${String(create?.["speech_eagerness"])}`,
  );
  if (faults.length > 0) fail(faults.join("; "));
  out(`pause smoke ok: ${PAUSE_RUNS} of ${PAUSE_RUNS}`);
}

async function liveCall(api: Api, line: CallTap) {
  const [tomorrow, later, smallTalk] = await Promise.all([
    line.synthesize(TOMORROW_QUESTION),
    line.synthesize(LATER_QUESTION),
    line.synthesize(SMALL_TALK),
  ]);
  const call = await startCall(api);
  const readThread = () => read<Thread>(api, `/threads/${call.conversationId}`);
  const turns = async () => (await readThread()).messages.filter((m) => m.memoId !== call.id);

  const since = (type: string, at: number) =>
    line.events.filter((e) => e.type === type && e.at > at);
  const spokenSince = (at: number) => since("session.output_transcript.delta", at);
  const firstWordSince = (at: number) => until("word of the voice", () => spokenSince(at)[0]?.at);
  const quiet = () =>
    until("pause of the voice", () => {
      const last = spokenSince(0).at(-1);
      return last && Date.now() - last.at > QUIET_MS ? true : undefined;
    });
  const seconds = (from: number, to: number) => ((to - from) / 1000).toFixed(1);
  const said = (from: number) =>
    spokenSince(from)
      .map((e) => e.delta)
      .join("")
      .trim();
  /** Says a question and resolves once the voice has been quiet again. */
  const question = async (audio: Uint8Array) => {
    const from = Date.now();
    const asked = await line.say(audio);
    await firstWordSince(from);
    return { from, asked };
  };
  const spoken = (from: number, asked: number) => {
    const words = spokenSince(from);
    return `first word after ${seconds(asked, words[0]?.at ?? asked)} s, last after ${seconds(asked, words.at(-1)?.at ?? asked)} s`;
  };

  // Tomorrow: the call starts with that day's appointments, so no Hermes turn.
  await Bun.sleep(1_000);
  const first = await question(tomorrow);
  await quiet();
  // A delegation that was about to become a turn has had the whole pause to show.
  const firstTurns = (await turns()).length;
  out(`--- tomorrow (from the call's appointments) ---`);
  out(`sent:  ${TOMORROW_QUESTION}`);
  out(`voice: ${said(first.from)}`);
  out(`answer: ${spoken(first.from, first.asked)}; Hermes turns: ${firstTurns}`);
  // Printed to compare the spoken appointments with the calendar (the owner's machine only).
  out((await Bun.$`bun ${join(ROOT, "scripts/agenda.ts")} 2`.text()).trim());

  // Another day: Hermes'.
  const second = await question(later);
  const taskAt = await until("Hermes turn", async () =>
    (await turns()).some((m) => m.role === "user") ? Date.now() : undefined,
  );
  const reply = await until("Hermes reply", async () => {
    const found = (await turns()).find((m) => m.role === "assistant");
    return found?.content;
  });
  const repliedAt = Date.now();
  const result = resultCommentary(reply, "de");
  const handedAt = await until(
    "result handed to the voice",
    () =>
      line.events.find((e) => e.type === "session.commentary.append" && e.content === result)?.at,
  );
  const answeredAt = await firstWordSince(handedAt);
  await quiet();
  const task = (await turns()).find((m) => m.role === "user")?.content ?? "";
  const delegatedAt = since("session.delegation.created", second.from)[0]?.at ?? second.asked;
  out(`--- another day (Hermes) ---`);
  out(`sent:  ${LATER_QUESTION}`);
  out(`task:  ${task}`);
  for (const e of since("session.commentary.append", second.from))
    out(`told:  ${e.content.slice(0, 600)}`);
  out(`voice: ${said(second.from)}`);
  out(`Hermes' answer spoken after ${seconds(second.asked, answeredAt)} s`);
  out(
    `split: delegation ${seconds(second.asked, delegatedAt)} s, transcript wait ${seconds(delegatedAt, taskAt)} s, Hermes ${seconds(taskAt, repliedAt)} s, hand-over ${seconds(repliedAt, handedAt)} s, voice ${seconds(handedAt, answeredAt)} s`,
  );

  // Small talk.
  const talk = await question(smallTalk);
  await quiet();
  out(`--- small talk ---`);
  out(`sent:  ${SMALL_TALK}`);
  out(`voice: ${said(talk.from)}`);
  out(spoken(talk.from, talk.asked));
  const delegations = since("session.delegation.created", 0);
  const talkDelegations = since("session.delegation.created", talk.from).length;
  out(`delegations: ${delegations.length} (${talkDelegations} for the small talk)`);

  const after = await turns();
  const ended = await api(`/calls/${call.id}/end`, { method: "POST" });
  const record = (await ended.json()) as Detail["call"];
  await printTiming(api, call.id);
  out(`call ${record.state}, reason ${record.reason}, ${record.seconds} s`);

  if (firstTurns !== 0) fail("tomorrow's question became a Hermes turn");
  const userTurns = after.filter((m) => m.role === "user");
  if (userTurns.length !== 1)
    fail(`${userTurns.length} Hermes turns, expected the other day's only`);
  const lower = task.toLowerCase();
  const missing = LATER_WORDS.filter((word) => !lower.includes(word));
  if (missing.length > 0) fail(`the task lacks: ${missing.join(", ")}`);
  if (record.reason !== "client") fail(`the call ended with reason ${record.reason}`);
  out("call smoke ok");
}

let failure: unknown;
try {
  await main();
} catch (error) {
  failure = error;
} finally {
  server?.kill();
  await server?.exited;
  tap?.stop();
  if (dataDir) await rm(dataDir, { recursive: true, force: true });
}
if (failure) {
  process.stderr.write(
    `call smoke FAILED: ${failure instanceof Error ? failure.message : JSON.stringify(failure)}\n`,
  );
  process.stderr.write(
    `--- server output (last ${TAIL_LINES} lines) ---\n${output.join("").split("\n").slice(-TAIL_LINES).join("\n")}\n`,
  );
  process.exit(1);
}
