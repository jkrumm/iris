#!/usr/bin/env bun
/**
 * Call smoke (mini only): boots a second iris-server on a free port with a temp data dir, the real audio door and the real Hermes, starts a
 * call, lets the door's loopback replay its recorded German question (`x-agw-live-loopback`: the door replays provider events, so no
 * provider and no spend), waits until the question has become a Hermes turn of the call's conversation and its result has reached the
 * voice model, hangs up and prints the transcript, the Hermes reply and the length.
 *
 *   make smoke-call        (runs under `secrets-run` with the repo's templates, like launch.sh)
 *
 * The real provider hop is out of reach while the door's status says so (agent-workflows docs/audio-door.md, "Status"): this proves the
 * door's create, attach, close and the whole path behind the sideband, not a model hearing speech. Exit 0 only when the voice model got a
 * Hermes result and the conversation holds the call, the turn and the reply.
 */
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { dirname, join } from "node:path";

const ROOT = dirname(import.meta.dir);
const WAIT_MS = Number(process.env["SMOKE_WAIT"] ?? 300) * 1000;
const HEALTH_DEADLINE_MS = 30_000;
const TAIL_LINES = 40;
const TOKEN = `smoke-${crypto.randomUUID()}`;

const out = (line: string) => process.stdout.write(`${line}\n`);
const output: string[] = [];
let server: Bun.Subprocess | undefined;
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
      AUDIO_DOOR_URL: process.env["AUDIO_DOOR_URL"] || "http://127.0.0.1:7792/v1",
      AUDIO_DOOR_TOKEN: await doorToken(),
      AUDIO_DOOR_LIVE_LOOPBACK: "1",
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

  const startedAt = Date.now();
  const res = await api("/calls", {
    method: "POST",
    body: JSON.stringify({ transport: { type: "websocket" }, language: "de" }),
  });
  if (res.status !== 201) fail(`POST /calls answered ${res.status}: ${await res.text()}`);
  const call = (await res.json()) as { id: string; conversationId: string; limits: unknown };
  out(`call ${call.id} started (door caps ${JSON.stringify(call.limits)})`);

  type Detail = {
    call: { state: string; seconds: number | null; reason: string | null };
    messages: { role: string; content: string }[];
  };
  type Thread = {
    memos: { kind?: string; state: string; summary: { headline: string } | null; mode: string }[];
    messages: { role: string; content: string; memoId: string }[];
  };
  const readDetail = async () => (await (await api(`/calls/${call.id}`)).json()) as Detail;
  const readThread = async () =>
    (await (await api(`/threads/${call.conversationId}`)).json()) as Thread;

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

let failure: unknown;
try {
  await main();
} catch (error) {
  failure = error;
} finally {
  server?.kill();
  await server?.exited;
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
