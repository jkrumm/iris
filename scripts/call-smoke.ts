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
 * `--live` opens a real session instead (it costs money) over a websocket, through `call-tap.ts`: three generated German questions go in
 * as audio (tomorrow's calendar, a day a week away, small talk) and the seconds to the spoken answers are printed, with the split of the
 * Hermes one and the appointments to compare by eye. Exit 0 only when tomorrow was answered with no Hermes turn, the other day became
 * one turn holding the whole question and its answer was spoken, the small talk made no turn and the call ended with reason `client`.
 */
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { resultCommentary } from "../server/src/call/call.js";
import { createCallTap, type CallTap } from "./call-tap.js";

const LIVE = process.argv.includes("--live");
const TOMORROW_QUESTION = "Was steht morgen in meinem Kalender, und wann beginnt der erste Termin?";
const LATER_QUESTION = "Und was steht heute in einer Woche in meinem Kalender?";
/** The words the other day's turn must hold, the last one the question's last. */
const LATER_WORDS = ["woche", "kalender"];
const SMALL_TALK = "Sag mal, wie viele Beine hat eigentlich eine Spinne?";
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

  if (tap) await liveCall(api, tap);
  else await replayCall(api);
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
  if (!entry?.summary?.headline.startsWith("Anruf, "))
    fail("the call is not one entry with its length");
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
