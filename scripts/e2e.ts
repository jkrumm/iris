#!/usr/bin/env bun
/**
 * Pipeline end to end against a server booted with IRIS_FAKES=1: send-memo drives a real recording
 * to `notified`, then the R1 endpoints are probed. Always kills the server; on failure prints its output.
 *
 *   make e2e
 */
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { FAKE_ARTIFACTS, FAKE_CALL_QUESTION } from "../server/src/ports/fakes.js";

const ROOT = dirname(import.meta.dir);
const HEALTH_DEADLINE_MS = 20_000;
const TAIL_LINES = 60;

// What the fake Hermes (compose.ts fakePorts) streams and then delivers.
const FAKE_REPLY = `Notiert. Zwei Dinge sind erledigt.\n\n${FAKE_ARTIFACTS}`;

const TOKEN = `e2e-${crypto.randomUUID()}`;
const output: string[] = [];
let server: Bun.Subprocess | undefined;
let dataDir: string | undefined;

const out = (line: string) => process.stdout.write(`${line}\n`);
const err = (line: string) => process.stderr.write(`${line}\n`);

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(`assertion failed: ${message}`);
}

function freePort(): number {
  const listener = Bun.serve({ port: 0, fetch: () => new Response() });
  const port = listener.port;
  void listener.stop(true);
  if (port === undefined) throw new Error("no free port");
  return port;
}

async function capture(stream: ReadableStream<Uint8Array>) {
  for await (const chunk of stream) output.push(new TextDecoder().decode(chunk));
}

async function waitHealthy(base: string) {
  const deadline = Date.now() + HEALTH_DEADLINE_MS;
  while (Date.now() < deadline) {
    if (server?.exitCode !== null) throw new Error(`server exited ${server?.exitCode} during boot`);
    const res = await fetch(`${base}/health`).catch(() => null);
    if (res?.ok) {
      const body = (await res.json()) as { status: string; degraded: string[] };
      assert(
        body.degraded.includes("fakes"),
        `/health lists "fakes" (got ${body.degraded.join(", ")})`,
      );
      return;
    }
    await Bun.sleep(200);
  }
  throw new Error(`server not healthy within ${HEALTH_DEADLINE_MS / 1000}s`);
}

interface SseEvent {
  event: string;
  data: {
    id?: string;
    text?: string;
    tool?: string;
    state?: string;
    title?: string;
    attempt?: number;
    seq?: number;
  };
}

/** Opens `GET /v1/events` and records every event until `stop()`; resolves once the server sent `ready`. */
async function watchEvents(base: string) {
  const controller = new AbortController();
  const events: SseEvent[] = [];
  const res = await fetch(`${base}/v1/events`, {
    headers: { authorization: `Bearer ${TOKEN}` },
    signal: controller.signal,
  });
  assert(res.status === 200 && res.body, `GET /events 200 (got ${res.status})`);
  const reader = res.body.getReader();
  const decoder = new TextDecoder();
  const pump = (async () => {
    let buffer = "";
    try {
      for (;;) {
        const part = await reader.read();
        if (part.done) return;
        buffer += decoder.decode(part.value, { stream: true });
        let end = buffer.indexOf("\n\n");
        while (end >= 0) {
          const block = buffer.slice(0, end);
          buffer = buffer.slice(end + 2);
          const event = /^event: (.+)$/m.exec(block)?.[1];
          const data = /^data: (.+)$/m.exec(block)?.[1];
          if (event && data) events.push({ event, data: JSON.parse(data) as SseEvent["data"] });
          end = buffer.indexOf("\n\n");
        }
      }
    } catch {
      // aborted by stop()
    }
  })();
  const deadline = Date.now() + 5_000;
  while (!events.some((e) => e.event === "ready")) {
    assert(Date.now() < deadline, "GET /events sent ready");
    await Bun.sleep(20);
  }
  return {
    events,
    stop: async () => {
      controller.abort();
      await pump;
    },
  };
}

interface ArtifactWire {
  index: number;
  kind: string;
  title?: string;
  format?: string;
  assetId: string;
  bytes: number;
}

/** The fake reply carries eight iris-show specs (every type, the chart in four kinds) and two iris-doc fences: all are listed and served with their content type. */
async function probeArtifacts(base: string, id: string) {
  const call = (path: string) =>
    fetch(`${base}/v1${path}`, { headers: { authorization: `Bearer ${TOKEN}` } });
  const detail = (await (await call(`/memos/${id}`)).json()) as { replyArtifacts?: ArtifactWire[] };
  const artifacts = detail.replyArtifacts ?? [];
  const shows = artifacts.filter((a) => a.kind === "show");
  const docs = artifacts.filter((a) => a.kind === "doc");
  assert(shows.length === 8, `eight show artifacts (got ${shows.length})`);
  assert(docs.length === 2, `two doc artifacts (got ${docs.length})`);
  assert(
    shows.every((a, i) => a.index === i && a.format === undefined),
    "show artifacts are indexed in order and carry no format",
  );

  const expected = [
    ...shows.map((a) => [a, "application/json"] as const),
    [docs[0], "text/markdown; charset=utf-8"] as const,
    [docs[1], "text/html; charset=utf-8"] as const,
  ];
  for (const [artifact, type] of expected) {
    assert(artifact, "artifact present");
    const res = await call(`/memos/${id}/assets/${artifact.assetId}`);
    assert(res.status === 200, `artifact asset is 200 (got ${res.status})`);
    const got = res.headers.get("content-type");
    assert(got === type, `artifact content type is ${type} (got ${got})`);
    const bytes = new Uint8Array(await res.arrayBuffer()).byteLength;
    assert(
      bytes === artifact.bytes,
      `artifact bytes match the wire (${bytes} vs ${artifact.bytes})`,
    );
    const csp = res.headers.get("content-security-policy");
    assert(
      type.startsWith("text/html") ? csp?.startsWith("sandbox;") === true : csp === null,
      `the sandbox CSP is on html only (got ${csp})`,
    );
  }
  const first = await (await call(`/memos/${id}/assets/${shows[0]?.assetId}`)).json();
  assert(
    (first as { type?: string }).type === "table",
    "the first show artifact is the table spec",
  );
  out(`e2e: ${artifacts.length} reply artifacts ok`);
}

/** The reply streams: at least two `memo.delta` events for the memo arrive before its `memo.done`, and they add up to the reply. */
function assertStreamed(events: SseEvent[], id: string) {
  const doneAt = events.findIndex((e) => e.event === "memo.done" && e.data.id === id);
  assert(doneAt >= 0, `memo.done arrived for memo ${id}`);
  const deltas = events
    .slice(0, doneAt)
    .filter((e) => e.event === "memo.delta" && e.data.id === id);
  assert(
    deltas.length >= 2,
    `at least two memo.delta events before memo.done (got ${deltas.length})`,
  );
  const text = deltas.map((e) => e.data.text).join("");
  assert(text === FAKE_REPLY, `the deltas add up to the reply (got ${JSON.stringify(text)})`);
  const tools = events.filter((e) => e.event === "memo.activity" && e.data.id === id);
  assert(tools.length >= 1, "a memo.activity event arrived");
  const states = tools.map((e) => e.data.state);
  assert(
    states.includes("started") && states.includes("done") && tools.every((e) => e.data.title),
    `a step is reported when it starts and when it ends, with a title (got ${states.join(",")})`,
  );
  out(`e2e: streamed ${deltas.length} deltas for memo ${id}`);
}

async function probe(base: string) {
  const call = (path: string, init: RequestInit = {}) =>
    fetch(`${base}/v1${path}`, {
      ...init,
      headers: new Headers({
        authorization: `Bearer ${TOKEN}`,
        ...Object.fromEntries(new Headers(init.headers)),
      }),
    });
  const json = { "content-type": "application/json" };

  const list = (await (await call("/memos?limit=1")).json()) as { items: { id: string }[] };
  const id = list.items[0]?.id;
  assert(id, "GET /memos?limit=1 returns the memo send-memo created");

  // The fake Hermes reports a kind, a headline and two tool names, like the `iris` skill's block and the stream would; the fake summarizer writes the summary.
  const memo = (await (await call(`/memos/${id}`)).json()) as HermesMemo;
  assert(memo.state === "notified", `the memo is notified (got ${memo.state})`);
  assertHermesResult(memo);
  const steps = memo.steps.map((step) => step.step).join(",");
  assert(
    steps === "transcribe,act,summarize,notify",
    `pipeline is transcribe, act, summarize, notify (got ${steps})`,
  );

  const register = await call("/devices/register", {
    method: "POST",
    headers: json,
    body: JSON.stringify({ name: "e2e phone", platform: "ios" }),
  });
  assert(register.status === 200, `POST /devices/register 200 (got ${register.status})`);

  const activity = await call(`/memos/${id}/activity-token`, {
    method: "PUT",
    headers: json,
    body: JSON.stringify({ token: "abcdef0123456789" }),
  });
  assert(activity.status === 204, `PUT activity-token 204 (got ${activity.status})`);

  // Audio is not kept once the memo is notified: the runner released it, so the recording route has nothing to serve.
  const audio = await call(`/memos/${id}/audio`, { headers: { range: "bytes=0-99" } });
  assert(audio.status === 404, `GET /audio of a notified memo 404 (got ${audio.status})`);

  const speech = await call(`/memos/${id}/speech`);
  const type = speech.headers.get("content-type");
  assert(speech.status === 200, `GET /speech 200 (got ${speech.status})`);
  assert(type?.startsWith("audio/mpeg"), `/speech is audio/mpeg (got ${type})`);
  assert((await speech.arrayBuffer()).byteLength > 0, "/speech has bytes");
  for (const variant of ["summary", "full"]) {
    const res = await call(`/memos/${id}/speech?variant=${variant}`);
    assert(res.status === 200, `GET /speech?variant=${variant} 200 (got ${res.status})`);
    assert((await res.arrayBuffer()).byteLength > 0, `/speech?variant=${variant} has bytes`);
  }
  const loud = await call(`/memos/${id}/speech?variant=loud`);
  assert(loud.status === 400, `GET /speech?variant=loud 400 (got ${loud.status})`);

  out(`e2e: R1 endpoints ok for memo ${id}`);
}

/** A typed memo skips transcribe: it reaches notified with no ingest or transcribe rows. */
async function probeTyped(base: string) {
  const send = Bun.spawn(
    [
      "bun",
      "scripts/send-memo.ts",
      "--text",
      "Erinnere mich morgen an den Zahnarzt.",
      "--url",
      base,
      "--token",
      TOKEN,
      "--mode",
      "hermes",
    ],
    { cwd: ROOT, stdout: "ignore", stderr: "ignore" },
  );
  assert((await send.exited) === 0, "send-memo --text reached notified (exit 0)");

  const call = (path: string) =>
    fetch(`${base}/v1${path}`, { headers: { authorization: `Bearer ${TOKEN}` } });
  const list = (await (await call("/memos?limit=1")).json()) as { items: { id: string }[] };
  const id = list.items[0]?.id;
  assert(id, "GET /memos?limit=1 returns the typed memo");
  const detail = (await (await call(`/memos/${id}`)).json()) as {
    state: string;
    transcript: string | null;
    segmentCount: number;
    typed?: boolean;
    steps: { step: string }[];
  };
  assert(detail.state === "notified", `typed memo is notified (got ${detail.state})`);
  assert(detail.transcript?.startsWith("Erinnere"), "typed memo keeps its text as transcript");
  assert(detail.typed === true, `typed memo carries typed: true (got ${detail.typed})`);
  assert(detail.segmentCount === 0, `typed memo has no segments (got ${detail.segmentCount})`);
  const steps = detail.steps.map((step) => step.step).join(",");
  assert(steps === "act,summarize,notify", `no ingest/transcribe rows (got ${steps})`);
  out(`e2e: typed memo ok for memo ${id}`);
}

interface TypedMemo {
  id: string;
  mode: string;
  state: string;
  route: string | null;
  threadId?: string;
  kind?: string;
  actions?: string[];
  summary: { headline: string; detail: string; spoken: string } | null;
  transcript: string | null;
  transcriptGist: string | null;
  steps: { step: string }[];
}

type HermesMemo = TypedMemo;

/** A memo that went through the fake Hermes: its kind and the two tool names are on it, the summary is the summarizer's, and it was not routed. */
function assertHermesResult(memo: HermesMemo) {
  assert(memo.kind === "note", `the memo carries Hermes's kind (got ${memo.kind})`);
  assert(
    memo.summary?.headline === "Notiz" && memo.summary.detail === "Details",
    `the summary is the summarizer's, not Hermes's headline (got ${JSON.stringify(memo.summary)})`,
  );
  assert(
    memo.actions?.join() === "fake_search,fake_write",
    `the memo lists the tools Hermes used (got ${memo.actions?.join()})`,
  );
  assert(memo.route === null, `a new memo has no route (got ${memo.route})`);
}

/** Sends `text` as a typed memo in `mode`, requires `notified`, and returns the memo it created. */
async function sendTyped(
  base: string,
  text: string,
  mode: string,
  threadId?: string,
): Promise<TypedMemo> {
  const send = Bun.spawn(
    [
      "bun",
      "scripts/send-memo.ts",
      "--text",
      text,
      "--url",
      base,
      "--token",
      TOKEN,
      "--mode",
      mode,
      ...(threadId ? ["--thread", threadId] : []),
    ],
    { cwd: ROOT, stdout: "ignore", stderr: "ignore" },
  );
  assert((await send.exited) === 0, `send-memo --text --mode ${mode} reached notified (exit 0)`);

  const call = (path: string) =>
    fetch(`${base}/v1${path}`, { headers: { authorization: `Bearer ${TOKEN}` } });
  const list = (await (await call("/memos?limit=1")).json()) as { items: { id: string }[] };
  const id = list.items[0]?.id;
  assert(id, `GET /memos?limit=1 returns the ${mode} memo`);
  return (await (await call(`/memos/${id}`)).json()) as TypedMemo;
}

/** Mode transcribe: a recording ends notified after transcribe, summarize and notify, with the transcript, a headline and no route or reply. */
async function probeTranscribe(base: string) {
  const send = Bun.spawn(
    [
      "bun",
      "scripts/send-memo.ts",
      "fixtures/audio/de-90s.m4a",
      "--url",
      base,
      "--token",
      TOKEN,
      "--mode",
      "transcribe",
    ],
    { cwd: ROOT, stdout: "inherit", stderr: "inherit" },
  );
  assert((await send.exited) === 0, "send-memo --mode transcribe reached notified (exit 0)");

  const call = (path: string) =>
    fetch(`${base}/v1${path}`, { headers: { authorization: `Bearer ${TOKEN}` } });
  const list = (await (await call("/memos?limit=1")).json()) as { items: { id: string }[] };
  const id = list.items[0]?.id;
  assert(id, "GET /memos?limit=1 returns the transcribe memo");
  const memo = (await (await call(`/memos/${id}`)).json()) as TypedMemo & {
    transcript: string | null;
    replyText: string | null;
  };
  assert(memo.mode === "transcribe", `memo keeps mode transcribe (got ${memo.mode})`);
  assert(memo.state === "notified", `transcribe memo is notified (got ${memo.state})`);
  assert(Boolean(memo.transcript), "transcribe memo carries the transcript");
  assert(memo.route === null, `transcribe memo has no route (got ${memo.route})`);
  assert(memo.replyText === null, "transcribe memo has no reply");
  assert(
    memo.summary?.headline === "Notiz" && memo.summary.headline !== memo.transcript?.slice(0, 60),
    `transcribe memo is titled by the summarizer, not its first words (got ${JSON.stringify(memo.summary)})`,
  );
  assert(
    memo.kind === undefined && memo.actions === undefined,
    "transcribe memo has no kind or actions",
  );
  const steps = memo.steps.map((step) => step.step).join(",");
  assert(
    steps === "transcribe,summarize,notify",
    `transcribe, summarize and notify ran (got ${steps})`,
  );

  await probeTranscriptContinue(base, memo.id);

  const typed = await sendTyped(base, "So wie getippt.", "transcribe");
  assert(typed.state === "notified", `typed transcribe memo is notified (got ${typed.state})`);
  assert(typed.route === null, "typed transcribe memo has no route");
  const typedSteps = typed.steps.map((step) => step.step).join(",");
  assert(
    typedSteps === "summarize,notify",
    `a typed transcribe memo summarizes and notifies (got ${typedSteps})`,
  );
  out("e2e: transcribe memo ok");
}

/**
 * A transcript continued with a recording and with typed text: the first memo's id is the thread, `GET /threads/:id` reads every
 * part back in order, and a Hermes thread and a transcript thread refuse each other's modes.
 */
async function probeTranscriptContinue(base: string, firstId: string) {
  const call = (path: string, init?: RequestInit) =>
    fetch(`${base}/v1${path}`, {
      ...init,
      headers: {
        authorization: `Bearer ${TOKEN}`,
        ...(init?.body ? { "content-type": "application/json" } : {}),
      },
    });
  const post = (path: string, body: unknown) =>
    call(path, { method: "POST", body: JSON.stringify(body) });

  const send = Bun.spawn(
    [
      "bun",
      "scripts/send-memo.ts",
      "fixtures/audio/de-90s.m4a",
      "--url",
      base,
      "--token",
      TOKEN,
      "--mode",
      "transcribe",
      "--thread",
      firstId,
    ],
    { cwd: ROOT, stdout: "inherit", stderr: "inherit" },
  );
  assert(
    (await send.exited) === 0,
    "send-memo --mode transcribe --thread reached notified (exit 0)",
  );
  const second = (await (await call("/memos?limit=1")).json()) as { items: { id: string }[] };
  const secondId = second.items[0]?.id;
  assert(secondId && secondId !== firstId, "the recorded continuation is a memo of its own");

  const typed = await sendTyped(base, "Und noch ein getippter Teil.", "transcribe", firstId);
  assert(
    typed.threadId === firstId,
    `a typed continuation joins the transcript (got ${typed.threadId})`,
  );

  const detailRes = await call(`/threads/${firstId}`);
  assert(
    detailRes.status === 200,
    `GET /threads/:id of a transcript is 200 (got ${detailRes.status})`,
  );
  const detail = (await detailRes.json()) as {
    thread: ThreadWire;
    memos: { id: string; threadId: string; transcript: string | null; state: string }[];
    messages: { memoId: string; role: string; content: string }[];
  };
  assert(
    detail.thread.kind === "transcript",
    `the thread is a transcript (got ${detail.thread.kind})`,
  );
  assert(detail.thread.id === firstId, "the thread is named by the first memo");
  assert(
    detail.memos.map((m) => m.id).join() === [firstId, secondId, typed.id].join(),
    `the parts read back in order (got ${detail.memos.map((m) => m.id).join()})`,
  );
  assert(
    detail.memos.every((m) => m.threadId === firstId && m.state === "notified"),
    "every part carries the thread id and is notified",
  );
  assert(
    detail.messages.every((m) => m.role === "user") && detail.messages.length === 3,
    "a transcript thread has one user message per part and no replies",
  );
  assert(detail.messages[2]?.content === "Und noch ein getippter Teil.", "the typed part is last");

  const collapsed = (await (await call("/memos?collapse=thread&limit=100")).json()) as {
    items: { id: string; threadId?: string; conversation?: { id: string; turns: number } }[];
  };
  const rows = collapsed.items.filter((m) => m.threadId === firstId);
  assert(
    rows.length === 1 && rows[0]?.id === typed.id,
    `the collapsed list shows the transcript once, as its newest part (got ${JSON.stringify(rows)})`,
  );
  assert(
    rows[0]?.conversation?.id === firstId && rows[0].conversation.turns === 3,
    "the row names the first part and three turns",
  );

  const threads = (await (await call("/threads")).json()) as { items: ThreadWire[] };
  const hermesThread = threads.items.find((t) => t.kind === "hermes");
  assert(hermesThread, "a hermes thread exists to refuse against");
  const refused = [
    await post("/memos/text", {
      id: crypto.randomUUID(),
      mode: "transcribe",
      startedAt: new Date().toISOString(),
      text: "x",
      threadId: hermesThread.id,
    }),
    await post("/memos/text", {
      id: crypto.randomUUID(),
      mode: "hermes",
      startedAt: new Date().toISOString(),
      text: "x",
      threadId: firstId,
    }),
  ];
  for (const res of refused) {
    assert(
      res.status === 409,
      `a thread of the other kind is refused with 409 (got ${res.status})`,
    );
    assert(
      ((await res.json()) as { error: string }).error === "conflict",
      "the refusal is the conflict code",
    );
  }
  out("e2e: transcript continuation ok");
}

/** The gist of the transcript: written for a transcript over 400 characters, null for a shorter one, in a Hermes and a transcribe memo. */
async function probeGist(base: string) {
  const long = "Das ist ein langer Gedanke, der ausführlich festgehalten wird. ".repeat(14).trim();
  const short = "Das ist ein kurzer Gedanke.".repeat(7);
  assert(
    long.length >= 880 && long.length <= 920,
    `the long text is about 900 characters (got ${long.length})`,
  );
  assert(short.length < 400, `the short text is under 400 characters (got ${short.length})`);
  for (const mode of ["hermes", "transcribe"]) {
    const withGist = await sendTyped(base, long, mode);
    assert(
      withGist.transcriptGist === "Gist.",
      `a ${mode} memo with a ${long.length}-character transcript has a gist (got ${withGist.transcriptGist})`,
    );
    const without = await sendTyped(base, short, mode);
    assert(
      without.transcriptGist === null,
      `a ${mode} memo with a ${short.length}-character transcript has none (got ${without.transcriptGist})`,
    );
  }
  out("e2e: transcript gist ok");
}

/** Every memo is a Hermes thread: a typed memo in the default mode reaches notified with Hermes's result and a thread id. */
async function probeHermesThread(base: string) {
  const memo = await sendTyped(
    base,
    "Was ist der Unterschied zwischen Mutex und Semaphor?",
    "hermes",
  );
  assert(memo.mode === "hermes", `memo keeps mode hermes (got ${memo.mode})`);
  assertHermesResult(memo);
  const { threadId } = memo;
  assert(
    typeof threadId === "string" && threadId !== "",
    `memo carries a threadId (got ${threadId})`,
  );
  out("e2e: hermes memo ok");
  await probeThreads(base, threadId);
  await probeLegacyModes(base);
}

/** The installed app still sends the older modes: they are stored as received and go to Hermes like any other. */
async function probeLegacyModes(base: string) {
  for (const mode of ["auto", "chat", "journal", "tab"]) {
    const memo = await sendTyped(base, "Notiere das bitte.", mode);
    assert(memo.mode === mode, `a ${mode} memo keeps its mode (got ${memo.mode})`);
    assertHermesResult(memo);
  }
  out("e2e: legacy modes ok");
}

interface ThreadWire {
  id: string;
  kind: string;
  lastMemoId: string | null;
}

/** Continues the chat memo's thread, then lists the threads and reads this one back with the conversation Iris recorded. */
async function probeThreads(base: string, threadId: string) {
  const continued = await sendTyped(base, "Und wann nehme ich welchen?", "hermes", threadId);
  assert(
    continued.threadId === threadId,
    `the reply stays in the thread (got ${continued.threadId})`,
  );

  const call = (path: string) =>
    fetch(`${base}/v1${path}`, { headers: { authorization: `Bearer ${TOKEN}` } });
  const list = (await (await call("/threads")).json()) as {
    items: ThreadWire[];
    nextCursor: string | null;
  };
  const listed = list.items.find((t) => t.id === threadId);
  assert(listed, `GET /threads lists the thread (got ${JSON.stringify(list.items)})`);
  assert(listed.kind === "hermes", `the thread is a hermes thread (got ${listed.kind})`);
  assert(list.items[0]?.id === threadId, "the continued thread is the newest update");

  const lastMemo = (await (await call("/memos?limit=1")).json()) as { items: { id: string }[] };
  assert(
    listed.lastMemoId === lastMemo.items[0]?.id,
    `the thread's last memo is the reply (got ${listed.lastMemoId})`,
  );

  const detailRes = await call(`/threads/${threadId}`);
  assert(detailRes.status === 200, `GET /threads/:id is 200 (got ${detailRes.status})`);
  const detail = (await detailRes.json()) as {
    thread: ThreadWire;
    memos: { id: string; threadId: string }[];
    messages: { memoId: string; role: string; content: string; createdAt: string }[];
  };
  assert(detail.memos.length === 2, `two memos ran in the thread (got ${detail.memos.length})`);
  const collapsed = (await (await call("/memos?collapse=thread&limit=100")).json()) as {
    items: { id: string; threadId?: string; conversation?: { id: string; turns: number } }[];
  };
  const row = collapsed.items.filter((m) => m.threadId === threadId);
  assert(
    row.length === 1 && row[0]?.id === continued.id && row[0].conversation?.turns === 2,
    `the collapsed list shows the conversation once, as its reply (got ${JSON.stringify(row)})`,
  );
  assert(
    detail.memos.every((m) => m.threadId === threadId),
    "every memo carries the thread id",
  );
  const roles = detail.messages.map((m) => m.role).join(",");
  assert(
    roles === "user,assistant,user,assistant",
    `the conversation has both turns (got ${roles})`,
  );
  assert(
    detail.messages[2]?.content === "Und wann nehme ich welchen?",
    "the reply is the third message",
  );
  assert(detail.messages[3]?.content === FAKE_REPLY, "the reply carries the assistant's answer");
  assert(
    detail.messages.map((m) => m.memoId).join() ===
      [threadId, threadId, continued.id, continued.id].join(),
    "each message names its memo",
  );
  assert(
    detail.messages.every((m) => m.createdAt),
    "each message is dated",
  );

  const missing = await call("/threads/does-not-exist");
  assert(missing.status === 404, `an unknown thread is 404 (got ${missing.status})`);
  out("e2e: threads ok");
}

/** An agent posts a table, the owner answers it by text: the fake Hermes echoes what the first turn's message carried. */
async function probePosts(base: string) {
  const call = (path: string, init?: RequestInit) =>
    fetch(`${base}/v1${path}`, {
      ...init,
      headers: {
        authorization: `Bearer ${TOKEN}`,
        ...(init?.body ? { "content-type": "application/json" } : {}),
      },
    });
  const table = "| project | cost |\n| --- | --- |\n| server | 3 |\n| app | 4 |";
  const res = await call("/posts", {
    method: "POST",
    body: JSON.stringify({
      from: "e2e",
      title: "Usage",
      body: `The week is in.\n\n${table}`,
      conversation: "e2e-usage",
    }),
  });
  assert(res.status === 201, `POST /posts 201 (got ${res.status})`);
  const { conversationId } = (await res.json()) as { conversationId: string };
  const unread = async () => {
    const detail = await call(`/threads/${conversationId}`);
    return ((await detail.json()) as { thread: { unread: number } }).thread.unread;
  };
  assert((await unread()) === 1, "the posted conversation has one unread post");

  const answered = await sendTyped(base, "Why is the app higher?", "hermes", conversationId);
  assert(answered.state === "notified", `the answer is notified (got ${answered.state})`);
  const detail = (await (await call(`/threads/${conversationId}`)).json()) as {
    messages: { role: string; content: string }[];
  };
  const roles = detail.messages.map((m) => m.role).join(",");
  assert(roles === "agent,user,assistant", `post, answer and reply in order (got ${roles})`);
  const told = detail.messages[2]?.content ?? "";
  assert(
    told.startsWith("## Posts in this conversation") && told.includes(table),
    `the first turn's message carries the post (got ${JSON.stringify(told)})`,
  );

  const read = await call(`/threads/${conversationId}/read`, { method: "POST" });
  assert(read.status === 200, `POST /threads/:id/read 200 (got ${read.status})`);
  assert((await unread()) === 0, "the read mark clears the unread count");
  out("e2e: posts ok");
}

interface CallDetailWire {
  call: {
    id: string;
    conversationId: string;
    state: string;
    reason: string | null;
    seconds: number | null;
  };
  messages: { role: string; content: string }[];
}

/**
 * A whole call against the fake live door: it asks one question and delegates it, the fake Hermes answers it as a turn of the call's
 * conversation (mode call, the call so far in front), the voice model's echo of the result is the call's second message, and after
 * the hang-up the conversation reads as a chat with the call as one entry.
 */
async function probeCall(base: string) {
  const call = (path: string, init: RequestInit = {}) =>
    fetch(`${base}/v1${path}`, {
      ...init,
      headers: { authorization: `Bearer ${TOKEN}`, "content-type": "application/json" },
    });
  const startRes = await call("/calls", {
    method: "POST",
    body: JSON.stringify({ transport: { type: "websocket" }, language: "de" }),
  });
  assert(startRes.status === 201, `POST /calls 201 (got ${startRes.status})`);
  const started = (await startRes.json()) as { id: string; conversationId: string; state: string };
  assert(started.state === "live", "the call is live");
  const second = await call("/calls", {
    method: "POST",
    body: JSON.stringify({ transport: { type: "websocket" } }),
  });
  assert(second.status === 409, `a second call is 409 (got ${second.status})`);

  const detail = async () => (await (await call(`/calls/${started.id}`)).json()) as CallDetailWire;
  const deadline = Date.now() + 20_000;
  let seen = await detail();
  while (!seen.messages.some((m) => m.role === "voice") && Date.now() < deadline) {
    await Bun.sleep(100);
    seen = await detail();
  }
  const owner = seen.messages.find((m) => m.role === "owner");
  const voice = seen.messages.find((m) => m.role === "voice");
  assert(
    owner?.content === FAKE_CALL_QUESTION,
    `the caller's question is stored (got ${owner?.content})`,
  );
  assert(
    voice?.content.includes("Das Telefongespräch bisher") &&
      voice.content.includes(FAKE_CALL_QUESTION),
    "the turn carried the call so far and its result reached the voice model",
  );

  const ended = await call(`/calls/${started.id}/end`, { method: "POST" });
  const record = (await ended.json()) as CallDetailWire["call"];
  assert(
    ended.status === 200 && record.state === "ended" && record.reason === "client",
    "the hang-up ends the call",
  );
  assert(record.seconds !== null && record.seconds >= 0, "the call has a length");

  const thread = (await (await call(`/threads/${started.conversationId}`)).json()) as {
    memos: { kind?: string; state: string; summary: { headline: string } | null }[];
    messages: { role: string; content: string }[];
  };
  const entry = thread.memos.find((memo) => memo.kind === "call");
  assert(
    entry?.summary?.headline.startsWith("Anruf, "),
    `the call is one entry with its length (got ${entry?.summary?.headline})`,
  );
  assert(
    thread.memos.length === 2,
    `the call and its turn are the conversation's memos (got ${thread.memos.length})`,
  );
  const contents = thread.messages.map((m) => `${m.role}:${m.content.slice(0, 20)}`);
  assert(
    thread.messages.filter((m) => m.content === FAKE_CALL_QUESTION).length === 2 &&
      thread.messages.some(
        (m) => m.role === "assistant" && m.content.includes("Das Telefongespräch bisher"),
      ),
    `the conversation reads as a chat: the call's speech, the turn and its reply (got ${contents.join(" | ")})`,
  );
  const next = await call("/calls", {
    method: "POST",
    body: JSON.stringify({ transport: { type: "websocket" } }),
  });
  assert(next.status === 201, `a new call can start after the hang-up (got ${next.status})`);
  const nextId = ((await next.json()) as { id: string }).id;
  await call(`/calls/${nextId}/end`, { method: "POST" });
  out("e2e: call ok");
}

async function main() {
  dataDir = await mkdtemp(join(tmpdir(), "iris-e2e-"));
  const port = freePort();
  const base = `http://127.0.0.1:${port}`;

  server = Bun.spawn(["bun", "server/src/index.ts"], {
    cwd: ROOT,
    stdout: "pipe",
    stderr: "pipe",
    env: {
      ...process.env,
      IRIS_FAKES: "1",
      IRIS_CALLS: "on",
      HOST: "127.0.0.1",
      PORT: String(port),
      IRIS_DATA: dataDir,
      IRIS_DEVICE_TOKENS: `${TOKEN}=e2e`,
      OTEL_EXPORTER_OTLP_ENDPOINT: "",
    },
  });
  void capture(server.stdout as ReadableStream<Uint8Array>);
  void capture(server.stderr as ReadableStream<Uint8Array>);

  await waitHealthy(base);
  const watcher = await watchEvents(base);
  const send = Bun.spawn(
    ["bun", "scripts/send-memo.ts", "fixtures/audio/de-90s.m4a", "--url", base, "--token", TOKEN],
    { cwd: ROOT, stdout: "inherit", stderr: "inherit" },
  );
  assert((await send.exited) === 0, "send-memo reached notified (exit 0)");
  await Bun.sleep(100);
  await watcher.stop();
  const first = (await (
    await fetch(`${base}/v1/memos?limit=1`, { headers: { authorization: `Bearer ${TOKEN}` } })
  ).json()) as { items: { id: string }[] };
  const firstId = first.items[0]?.id;
  assert(firstId, "GET /memos?limit=1 returns the first memo");
  assertStreamed(watcher.events, firstId);
  await probeArtifacts(base, firstId);
  await probe(base);
  await probeTyped(base);
  await probeHermesThread(base);
  await probeTranscribe(base);
  await probeGist(base);
  await probePosts(base);
  await probeCall(base);
}

async function cleanup() {
  server?.kill();
  await server?.exited;
  if (dataDir) await rm(dataDir, { recursive: true, force: true });
}

for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.on(signal, () => void cleanup().finally(() => process.exit(130)));
}

let failure: unknown;
try {
  await main();
} catch (error) {
  failure = error;
} finally {
  await cleanup();
}

if (failure) {
  const reason = failure instanceof Error ? failure.message : JSON.stringify(failure);
  err(`e2e FAILED: ${reason}`);
  err(`--- server output (last ${TAIL_LINES} lines) ---`);
  err(output.join("").split("\n").slice(-TAIL_LINES).join("\n"));
  process.exit(1);
}
out("e2e ok");
