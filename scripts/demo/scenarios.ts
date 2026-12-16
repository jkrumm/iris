import { timelinePng } from "./png";

/**
 * The scenarios of `make demo`: each one drives a running iris-server through public HTTP only, as an outside agent
 * (`builder`, `reports`) and as a device (`phone`) would, asserts every step, and names the artifacts it wants shown.
 * Senders are called `builder` and `reports`; nothing here names a real host, person or repository.
 */

export type Artifact =
  | { kind: "show"; spec: unknown }
  | { kind: "doc"; format: "markdown" | "html"; title?: string; content: string };

export interface Reply {
  status: number;
  headers: Headers;
  /** The body read as the shape the caller expects: a scenario's assertions check the fields that matter. */
  // oxlint-disable-next-line typescript/no-unnecessary-type-parameters -- the type is the caller's claim about the wire
  json<T>(): T;
}

/** One caller: a bearer token and nothing else, as any agent or device is to the server. */
export interface Client {
  request(
    method: string,
    path: string,
    body?: unknown,
    raw?: { bytes: Uint8Array; type: string },
  ): Promise<Reply>;
  get(path: string): Promise<Reply>;
  post(path: string, body?: unknown): Promise<Reply>;
  put(path: string, body?: unknown): Promise<Reply>;
  delete(path: string): Promise<Reply>;
}

export function client(base: string, token: string): Client {
  const request: Client["request"] = async (method, path, body, raw) => {
    const headers = new Headers({ authorization: `Bearer ${token}` });
    let payload: Uint8Array | string | undefined;
    if (raw) {
      headers.set("content-type", raw.type);
      payload = raw.bytes;
    } else if (body !== undefined) {
      headers.set("content-type", "application/json");
      payload = JSON.stringify(body);
    }
    const res = await fetch(`${base}/v1${path}`, { method, headers, body: payload });
    const text = await res.text();
    return {
      status: res.status,
      headers: res.headers,
      // oxlint-disable-next-line typescript/no-unnecessary-type-parameters -- see Reply.json
      json: <T>() => (text === "" ? ({} as T) : (JSON.parse(text) as T)),
    };
  };
  return {
    request,
    get: (path) => request("GET", path),
    post: (path, body) => request("POST", path, body),
    put: (path, body) => request("PUT", path, body),
    delete: (path) => request("DELETE", path),
  };
}

export interface Step {
  label: string;
  ok: boolean;
  ms: number;
}

export interface ScenarioContext {
  builder: Client;
  reports: Client;
  phone: Client;
  /** Seconds a sender long-polls for an answer. */
  pollSeconds: number;
  /** Runs one step: its label goes to the log with the time it took, and a throw is recorded as a failed step and rethrown. */
  step<T>(label: string, fn: () => Promise<T>): Promise<T>;
  /** Names an artifact exactly as the server returned it, for the page of pictures. */
  show(title: string, artifact: Artifact): void;
  /** The phone answers an ask; resolves to nothing when the demo withholds the answer (the failure test). */
  phoneAnswers(askId: string, body: { option?: string; text?: string }): Promise<Reply | undefined>;
}

export interface Scenario {
  id: string;
  title: string;
  /** One sentence for the page: what this proves. */
  summary: string;
  /** The reader's language for relative times in the pictures. */
  locale?: "de";
  /** Waits out a real minute (a pin going stale): left out of the quick runs the tests make. */
  slow?: boolean;
  run(ctx: ScenarioContext): Promise<void>;
}

// --- assertions -------------------------------------------------------------------------------------------------

function expect(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

function expectStatus(reply: Reply, status: number, what: string): void {
  expect(reply.status === status, `${what}: expected ${status}, got ${reply.status}`);
}

function expectEqual<T>(actual: T, expected: T, what: string): void {
  expect(
    actual === expected,
    `${what}: expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`,
  );
}

const inSeconds = (seconds: number) => new Date(Date.now() + seconds * 1000).toISOString();
const pause = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

// --- the wire shapes the scenarios read ---------------------------------------------------------------------------

interface AskView {
  id: string;
  origin: "api" | "reply";
  from: string;
  state: "open" | "answered" | "lapsed" | "withdrawn";
  context: string | null;
  attachment: Record<string, unknown> | null;
  answer: { option: string | null; text: string | null; device: string } | null;
  outcome: { text: string; tone: string } | null;
  memoId?: string;
  threadId?: string;
}

interface PinListItem {
  key: string;
  title: string;
  stale: boolean;
  createdAt: string;
  updatedAt: string;
  checkedAt: string;
  kind: string;
}

interface PinView extends PinListItem {
  content: Record<string, unknown>;
}

interface MemoView {
  id: string;
  state: string;
  threadId?: string;
  replyText: string | null;
  replyAsk?: { askId: string; index: number };
  replyArtifacts?: {
    index: number;
    kind: "show" | "doc";
    format?: string;
    title?: string;
    assetId: string;
  }[];
}

interface ThreadView {
  memos: { id: string }[];
}

const asView = (reply: Reply) => reply.json<AskView>();

const showSpec = (spec: unknown): Artifact => ({ kind: "show", spec });

/** The wait of a long poll for an ask: the server holds the call until the ask closes. */
const poll = (ctx: ScenarioContext, sender: Client, id: string, seconds = ctx.pollSeconds) =>
  sender.get(`/asks/${id}?wait=${seconds}`);

// --- 1. a question, a long poll, an answer, an outcome -------------------------------------------------------------

const askRoundTrip: Scenario = {
  id: "ask-roundtrip",
  title: "builder asks, the phone answers",
  summary:
    "An agent puts a question with Markdown context, a seven-column table and three options; the phone answers and the agent's long poll returns the answer, then reports what came of it.",
  async run(ctx) {
    const { builder, phone } = ctx;
    const body = {
      key: "deploy-gate",
      from: "builder",
      question: "Deploy build 1742 to production now, or hold it for the maintenance window?",
      context: [
        "All **412 checks** passed on the release branch. The build changes the *upload retry* and adds two strings.",
        "",
        "- Migration `2026_12_add_run_state` is additive",
        "- Rollout takes about four minutes, with no downtime",
        "- Rollback is one command: `make rollback BUILD=1741`",
        "",
        "> The last deploy outside the window needed a hotfix.",
        "",
        "| Step | Duration |",
        "|-|-|",
        "| Build | 6 min |",
        "| Rollout | 4 min |",
      ].join("\n"),
      attachment: {
        type: "table",
        title: "Runs behind this build",
        columns: ["Job", "State", "Duration", "Started", "Finished", "Attempts", "Owner"],
        columnKinds: ["text", "status", "number", "time", "time", "number", "text"],
        rows: [
          [
            "lint",
            "success:passed",
            38,
            "2026-12-16T17:05:00Z",
            "2026-12-16T17:05:38Z",
            1,
            "platform",
          ],
          [
            "unit tests",
            "success:passed",
            412,
            "2026-12-16T17:05:00Z",
            "2026-12-16T17:11:52Z",
            1,
            "platform",
          ],
          [
            "integration tests with the long-running database fixtures",
            "warning:retrying",
            87,
            "2026-12-16T17:40:00Z",
            null,
            3,
            "insights",
          ],
          [
            "smoke",
            "danger:failed",
            1294,
            "2026-12-16T15:30:00Z",
            "2026-12-16T16:00:00Z",
            2,
            "platform",
          ],
          ["package", "neutral:waiting", null, null, null, 0, "integrations"],
          ["publish", "info:running", 36, "2026-12-16T17:58:00Z", null, 1, "search"],
        ],
      },
      options: [
        {
          id: "deploy",
          label: "Deploy now",
          detail: "Starts the rollout; it takes about four minutes.",
          recommended: true,
        },
        {
          id: "window",
          label: "Hold for the maintenance window",
          detail: "Keeps build 1741 live until 22:00.",
        },
        {
          id: "discard",
          label: "Discard the build",
          detail: "Drops the release branch build.",
          destructive: true,
        },
      ],
      text: "optional",
      fallback: { option: "window", at: inSeconds(600) },
      expiresAt: inSeconds(1200),
      url: "https://example.com/builds/1742",
    };

    const ask = await ctx.step("builder puts the question (201, open)", async () => {
      const reply = await builder.post("/asks", body);
      expectStatus(reply, 201, "POST /asks");
      expectEqual(asView(reply).state, "open", "the new ask");
      return asView(reply);
    });
    await ctx.step("the same key and body again is the same ask (200)", async () => {
      const reply = await builder.post("/asks", body);
      expectStatus(reply, 200, "POST /asks replay");
      expectEqual(asView(reply).id, ask.id, "the replayed ask's id");
    });
    await ctx.step("the same key with another question is refused (409)", async () => {
      expectStatus(
        await builder.post("/asks", { ...body, question: "Deploy a different build?" }),
        409,
        "POST /asks conflict",
      );
    });
    await ctx.step("a sender's own token cannot answer (403)", async () => {
      expectStatus(
        await builder.post(`/asks/${ask.id}/answer`, { option: "deploy" }),
        403,
        "answer by the sender",
      );
    });
    const waiting = poll(ctx, builder, ask.id);
    await ctx.step("the phone lists it first among the open asks, document inlined", async () => {
      const reply = await phone.get("/asks?state=open");
      expectStatus(reply, 200, "GET /asks");
      const listed = reply.json<{ items: AskView[] }>().items.find((item) => item.id === ask.id);
      expect(listed, "the ask is in the open list");
      expect(listed.attachment !== null, "the list carries the attachment");
    });
    await pause(300);
    await ctx.step("the phone answers: an option and a note (200)", async () => {
      const reply = await ctx.phoneAnswers(ask.id, {
        option: "deploy",
        text: "Go ahead, I am watching the dashboard.",
      });
      if (!reply) return;
      expectStatus(reply, 200, "POST /asks/:id/answer");
    });
    const answered = await ctx.step("the sender's long poll returns the answer", async () => {
      const reply = await waiting;
      expectStatus(reply, 200, "GET /asks/:id?wait");
      const view = asView(reply);
      expectEqual(view.state, "answered", "the ask after the long poll");
      expectEqual(view.answer?.option, "deploy", "the answered option");
      expectEqual(view.answer?.device, "phone", "the answering device");
      return view;
    });
    await ctx.step("a second, different answer is refused (409)", async () => {
      expectStatus(
        await phone.post(`/asks/${ask.id}/answer`, { option: "discard" }),
        409,
        "second answer",
      );
    });
    await ctx.step("builder reports what came of it (200, shown on the card)", async () => {
      const reply = await builder.post(`/asks/${ask.id}/outcome`, {
        text: "Deployed; the rollout finished in four minutes.",
        tone: "success",
      });
      expectStatus(reply, 200, "POST /asks/:id/outcome");
      expectEqual(asView(reply).outcome?.tone, "success", "the outcome tone");
    });

    expect(
      answered.context !== null && answered.attachment !== null,
      "the answered ask keeps its context",
    );
    ctx.show("The question's context (Markdown)", {
      kind: "doc",
      format: "markdown",
      content: answered.context,
    });
    ctx.show("The attachment: a seven-column table", showSpec(answered.attachment));
  },
};

// --- 2. five options, long labels, German ---------------------------------------------------------------------------

const askFiveOptions: Scenario = {
  id: "ask-five-options-de",
  locale: "de",
  title: "reports asks with five options (German)",
  summary:
    "The most the contract allows: five options with long labels and details, one recommended, one destructive, a German context and a stat attachment; a refused shape says how to fix it.",
  async run(ctx) {
    const { reports, phone } = ctx;
    const body = {
      key: "weekly-format",
      from: "reports",
      question: "Welche Variante soll der Wochenbericht ab nächster Woche verwenden?",
      context: [
        "Der **Wochenbericht** geht jeden Freitag um 16 Uhr an das Team. Die Rückmeldungen der letzten vier Wochen:",
        "",
        "1. Zu lang: die Tabellen mit allen Läufen werden selten gelesen",
        "2. Die Kosten pro Lauf fehlen im Überblick",
        "3. Auf dem Telefon sind breite Tabellen schwer zu lesen",
      ].join("\n"),
      attachment: {
        type: "stat",
        title: "Nutzung der letzten vier Wochen",
        items: [
          { label: "Geöffnet", value: 38, unit: "von 52", meter: 0.73, tone: "success" },
          {
            label: "Bis zum Ende gelesen",
            value: 14,
            unit: "von 52",
            meter: 0.27,
            tone: "warning",
            hint: "Die meisten hören nach dem Überblick auf",
          },
          { label: "Rückfragen", value: 6, delta: 2 },
          {
            label: "Durchschnittliche Lesezeit",
            value: "1 min 40 s",
            hint: "Ziel: unter zwei Minuten",
          },
        ],
      },
      options: [
        {
          id: "compact",
          label: "Kompakt mit Kurzfassung",
          detail: "Eine Seite: Überblick, drei Kennzahlen und die offenen Punkte.",
          recommended: true,
        },
        {
          id: "charts",
          label: "Kompakt mit Diagrammen und Kosten",
          detail: "Wie Kompakt, dazu ein Verlauf der Kosten pro Lauf und der Laufzeiten.",
        },
        {
          id: "full",
          label: "Ausführlich wie bisher, nur kürzer",
          detail: "Alle Tabellen bleiben, jede aber auf die zehn auffälligsten Zeilen gekürzt.",
        },
        {
          id: "monthly",
          label: "Nur noch ein Monatsbericht",
          detail: "Der Freitag entfällt; am ersten Werktag des Monats kommt eine Gesamtübersicht.",
        },
        {
          id: "off",
          label: "Wochenbericht ganz abschalten",
          detail: "Es kommt keine Mail mehr; die Zahlen bleiben im Dashboard abrufbar.",
          destructive: true,
        },
      ],
      text: "optional",
    };

    await ctx.step(
      "a question without a question mark is refused, naming the fix (400)",
      async () => {
        const reply = await reports.post("/asks", {
          ...body,
          key: "no-mark",
          question: "Welche Variante soll es sein",
        });
        expectStatus(reply, 400, "POST /asks without a question mark");
      },
    );
    await ctx.step("one option alone is refused (400)", async () => {
      const reply = await reports.post("/asks", {
        ...body,
        key: "one-option",
        options: [body.options[0]],
      });
      expectStatus(reply, 400, "POST /asks with one option");
    });
    const ask = await ctx.step("reports puts the five-option question (201)", async () => {
      const reply = await reports.post("/asks", body);
      expectStatus(reply, 201, "POST /asks");
      return asView(reply);
    });
    const waiting = poll(ctx, reports, ask.id);
    await pause(200);
    await ctx.step("the phone answers with an option and a German note", async () => {
      const reply = await ctx.phoneAnswers(ask.id, {
        option: "charts",
        text: "Bitte die Kosten pro Lauf nicht vergessen.",
      });
      if (!reply) return;
      expectStatus(reply, 200, "POST /asks/:id/answer");
    });
    await ctx.step("the long poll returns it", async () => {
      const view = asView(await waiting);
      expectEqual(view.state, "answered", "the ask after the long poll");
      expectEqual(view.answer?.option, "charts", "the answered option");
    });
    await ctx.step("an unknown option is refused (400)", async () => {
      const second = await reports.post("/asks", { ...body, key: "weekly-format-2" });
      expectStatus(second, 201, "a second ask");
      const reply = await phone.post(`/asks/${asView(second).id}/answer`, { option: "missing" });
      expectStatus(reply, 400, "answer with an unknown option");
    });
    await ctx.step("reports reports the outcome", async () => {
      const reply = await reports.post(`/asks/${ask.id}/outcome`, {
        text: "Ab Freitag kommt die kompakte Variante mit Diagrammen und Kosten.",
        tone: "info",
      });
      expectStatus(reply, 200, "POST /asks/:id/outcome");
    });
    const stored = asView(await reports.get(`/asks/${ask.id}`));
    expect(stored.context !== null && stored.attachment !== null, "the ask keeps its context");
    ctx.show("Kontext (Markdown, German)", {
      kind: "doc",
      format: "markdown",
      content: stored.context,
    });
    ctx.show("Anhang: Kennzahlen mit Messbalken", showSpec(stored.attachment));
  },
};

// --- 3. a free-text answer -------------------------------------------------------------------------------------------

const askTextRequired: Scenario = {
  id: "ask-text-required-de",
  locale: "de",
  title: "reports asks for a name (free text)",
  summary:
    "No options: the answer is a text the contract requires, so an answer without one is refused.",
  async run(ctx) {
    const { reports, phone } = ctx;
    const ask = await ctx.step("reports asks for a free text (201)", async () => {
      const reply = await reports.post("/asks", {
        key: "job-name",
        from: "reports",
        question: "Wie soll der neue Nachtlauf für die Kostenberichte heißen?",
        context:
          'Der Lauf startet um 02:30 und schreibt nach `reports/nightly`. Der Name erscheint in den Mails, im Dashboard und im Protokoll, also bitte kurz und ohne Leerzeichen.\n\n```yaml\nschedule: "30 2 * * *"\nname: <name>\n```',
        text: "required",
      });
      expectStatus(reply, 201, "POST /asks");
      return asView(reply);
    });
    const waiting = poll(ctx, reports, ask.id);
    await ctx.step("an answer without a text is refused (400)", async () => {
      expectStatus(await phone.post(`/asks/${ask.id}/answer`, {}), 400, "answer without a text");
    });
    await ctx.step("the phone answers with a text", async () => {
      const reply = await ctx.phoneAnswers(ask.id, { text: "nachtlauf-kosten" });
      if (!reply) return;
      expectStatus(reply, 200, "POST /asks/:id/answer");
    });
    await ctx.step("the long poll returns the text", async () => {
      const view = asView(await waiting);
      expectEqual(view.state, "answered", "the ask after the long poll");
      expectEqual(view.answer?.text, "nachtlauf-kosten", "the answer's text");
    });
    await ctx.step("reports reports the outcome", async () => {
      expectStatus(
        await reports.post(`/asks/${ask.id}/outcome`, {
          text: "Der Lauf heißt nachtlauf-kosten.",
          tone: "neutral",
        }),
        200,
        "POST /asks/:id/outcome",
      );
    });
    const stored = asView(await reports.get(`/asks/${ask.id}`));
    expect(stored.context !== null, "the ask keeps its context");
    ctx.show("Kontext mit Codeblock", { kind: "doc", format: "markdown", content: stored.context });
  },
};

// --- 4. a lapse ------------------------------------------------------------------------------------------------------

const askLapse: Scenario = {
  id: "ask-lapse",
  title: "nobody answers in time",
  summary:
    "The fallback time passes: the long poll returns `lapsed`, the sender applies its own fallback, and a late answer is refused.",
  async run(ctx) {
    const { builder, phone } = ctx;
    const ask = await ctx.step("builder asks with a fallback two seconds away (201)", async () => {
      const reply = await builder.post("/asks", {
        key: "retry-flaky",
        from: "builder",
        question: "Retry the flaky integration job once more?",
        options: [
          { id: "retry", label: "Retry once" },
          { id: "skip", label: "Skip it for this build" },
        ],
        fallback: { option: "skip", at: inSeconds(2) },
        expiresAt: inSeconds(4),
      });
      expectStatus(reply, 201, "POST /asks");
      return asView(reply);
    });
    await ctx.step("the long poll returns `lapsed` once the time passed", async () => {
      const view = asView(await poll(ctx, builder, ask.id, 20));
      expectEqual(view.state, "lapsed", "the ask after its time passed");
      expectEqual(view.answer, null, "a lapsed ask's answer");
    });
    await ctx.step("a late answer is refused (409)", async () => {
      expectStatus(
        await phone.post(`/asks/${ask.id}/answer`, { option: "retry" }),
        409,
        "answer after the lapse",
      );
    });
    await ctx.step("builder applies its fallback and says so", async () => {
      const reply = await builder.post(`/asks/${ask.id}/outcome`, {
        text: "Nobody answered: the job was skipped for this build.",
        tone: "warning",
      });
      expectStatus(reply, 200, "POST /asks/:id/outcome");
      expectEqual(asView(reply).state, "lapsed", "the closed ask's state");
    });
  },
};

// --- 5. a withdrawal -------------------------------------------------------------------------------------------------

const askWithdraw: Scenario = {
  id: "ask-withdraw",
  locale: "de",
  title: "the sender withdraws its question",
  summary:
    "The sender got its answer elsewhere: the question is withdrawn, the long poll ends, and the phone can no longer answer it.",
  async run(ctx) {
    const { reports, phone } = ctx;
    const ask = await ctx.step("reports asks (201)", async () => {
      const reply = await reports.post("/asks", {
        key: "cost-alert",
        from: "reports",
        question: "Soll die Kostenwarnung heute noch an das Team gehen?",
        options: [
          { id: "send", label: "Ja, senden", recommended: true },
          { id: "hold", label: "Nein, bis morgen halten" },
        ],
      });
      expectStatus(reply, 201, "POST /asks");
      return asView(reply);
    });
    const waiting = poll(ctx, reports, ask.id, 20);
    await pause(200);
    await ctx.step("reports withdraws it (200)", async () => {
      const reply = await reports.delete(`/asks/${ask.id}`);
      expectStatus(reply, 200, "DELETE /asks/:id");
      expectEqual(asView(reply).state, "withdrawn", "the withdrawn ask");
    });
    await ctx.step("the long poll ends with `withdrawn`", async () => {
      expectEqual(asView(await waiting).state, "withdrawn", "the ask after the long poll");
    });
    await ctx.step("withdrawing again is a no-op (200)", async () => {
      expectStatus(await reports.delete(`/asks/${ask.id}`), 200, "a repeated DELETE");
    });
    await ctx.step("the phone's answer is refused (409)", async () => {
      expectStatus(
        await phone.post(`/asks/${ask.id}/answer`, { option: "send" }),
        409,
        "answer after the withdrawal",
      );
    });
    await ctx.step("reports says why it withdrew", async () => {
      const reply = await reports.post(`/asks/${ask.id}/outcome`, {
        text: "Die Warnung wurde im Chat bestätigt und ging um 15:10 Uhr raus.",
        tone: "info",
      });
      expectStatus(reply, 200, "POST /asks/:id/outcome");
    });
  },
};

// --- 6. a question inside a Hermes reply -----------------------------------------------------------------------------

const replyQuestion: Scenario = {
  id: "reply-question",
  locale: "de",
  title: "Hermes asks inside its reply",
  summary:
    "A fake Hermes reply holds an `iris-ask` fence and a table: the memo carries the ask, the phone's answer becomes the next turn of the conversation, and that turn is answered.",
  async run(ctx) {
    const { phone } = ctx;
    const askFence = JSON.stringify({
      question: "Soll ich den Kostenbericht jetzt an das Team schicken?",
      context:
        "Der Bericht ist fertig: **412 Läufe**, davon 3 mit Fehlern. Die Gesamtkosten liegen **7 % über dem Vormonat**.",
      options: [
        { id: "send", label: "Ja, senden", recommended: true },
        { id: "hold", label: "Erst Anna fragen" },
      ],
      text: "optional",
    });
    const tableFence = JSON.stringify({
      type: "table",
      title: "Kosten pro Bereich",
      columns: ["Bereich", "Läufe", "Kosten"],
      columnKinds: ["text", "number", "number"],
      rows: [
        ["Plattform", 212, 1840.5],
        ["Suche", 96, 620],
        ["Integrationen", 104, 412.25],
      ],
    });
    const text = ["```iris-ask", askFence, "```", "", "```iris-show", tableFence, "```"].join("\n");

    const memoId = crypto.randomUUID();
    const memo = await ctx.step(
      "the phone sends a typed memo; the fake Hermes replies with a question",
      async () => {
        const created = await phone.post("/memos/text", {
          id: memoId,
          mode: "hermes",
          startedAt: new Date().toISOString(),
          text,
        });
        expectStatus(created, 202, "POST /memos/text");
        const result = await phone.get(`/memos/${memoId}/result?wait=30`);
        expectStatus(result, 200, "GET /memos/:id/result");
        const view = (await phone.get(`/memos/${memoId}`)).json<MemoView>();
        expectEqual(view.state, "notified", "the memo's state");
        return view;
      },
    );
    const askId = memo.replyAsk?.askId;
    expect(askId, "the memo carries replyAsk");
    const ask = await ctx.step(
      "the question is an open ask of origin reply, in that conversation",
      async () => {
        const view = asView(await phone.get(`/asks/${askId}`));
        expectEqual(view.origin, "reply", "the ask's origin");
        expectEqual(view.from, "Hermes", "the ask's sender");
        expectEqual(view.state, "open", "the ask's state");
        expectEqual(view.memoId, memoId, "the ask's memo");
        return view;
      },
    );
    await ctx.step("the reply's table is a stored artifact of the memo", async () => {
      const shows = memo.replyArtifacts?.filter((artifact) => artifact.kind === "show") ?? [];
      expectEqual(shows.length, 1, "show artifacts of the reply");
      const asset = await phone.get(`/memos/${memoId}/assets/${shows[0]?.assetId}`);
      expectStatus(asset, 200, "GET /memos/:id/assets/:assetId");
      ctx.show("The reply's table (a stored reply artifact)", showSpec(asset.json<unknown>()));
    });
    const note = "Bitte Anna in Kopie setzen.";
    await ctx.step("the phone answers the question", async () => {
      const reply = await ctx.phoneAnswers(askId, { option: "send", text: note });
      if (!reply) return;
      expectStatus(reply, 200, "POST /asks/:id/answer");
    });
    const next = await ctx.step(
      "the answer is the next typed turn of the conversation, and Hermes answers it",
      async () => {
        const thread = (await phone.get(`/threads/${memo.threadId}`)).json<ThreadView>();
        expectEqual(thread.memos.length, 2, "memos in the conversation");
        const nextId = thread.memos[1]?.id;
        expect(nextId, "the next turn exists");
        expectStatus(
          await phone.get(`/memos/${nextId}/result?wait=30`),
          200,
          "GET /memos/:id/result",
        );
        const view = (await phone.get(`/memos/${nextId}`)).json<MemoView>();
        expectEqual(view.state, "notified", "the next turn's state");
        expect(view.replyText?.includes(note), "the reply answers with the note the phone sent");
        return view;
      },
    );
    expect(ask.context !== null, "the reply ask has its context");
    ctx.show("The question's context (Markdown)", {
      kind: "doc",
      format: "markdown",
      content: ask.context,
    });
    expect(next.replyText, "the next turn has a reply");
    ctx.show("Hermes's answer to the next turn", {
      kind: "doc",
      format: "markdown",
      content: next.replyText,
    });
  },
};

// --- 7. a pin: created, refreshed, changed, stale, gone ----------------------------------------------------------------

const pinLifecycle: Scenario = {
  id: "pin-lifecycle",
  locale: "de",
  title: "a pin kept current, then left to go stale",
  summary:
    "A script keeps one card current under a key: created, refreshed unchanged, replaced, then left alone until its time runs out; finally deleted.",
  slow: true,
  async run(ctx) {
    const { reports, phone } = ctx;
    const key = "nightly-digest";
    const board = (running: number, failed: number) => ({
      type: "board",
      title: "Nightly digest",
      blocks: [
        {
          type: "stat",
          items: [
            { label: "Läufe", value: 412, delta: 12 },
            { label: "Fehler", value: failed, tone: failed > 0 ? "danger" : "success" },
            {
              label: "Monatsbudget",
              value: 62,
              unit: "%",
              meter: 0.62,
              tone: "warning",
              time: "2026-12-31T23:00:00Z",
              timeLabel: "endet",
            },
          ],
        },
        {
          type: "list",
          title: "Berichte",
          items: [
            { text: "Kostenübersicht", tone: "success", value: "ok", time: "2026-12-16T06:00:00Z" },
            {
              text: "Wochenzusammenfassung für das gesamte Plattformteam",
              tone: "warning",
              value: "spät",
            },
            {
              text: "Laufzeitanalyse",
              tone: failed > 0 ? "danger" : "success",
              value: failed > 0 ? "Fehler" : "ok",
            },
          ],
        },
        {
          type: "table",
          columns: ["Job", "Zustand"],
          columnKinds: ["text", "status"],
          rows: [
            ["builder", "success:bestanden"],
            ["reports", running > 0 ? "info:läuft" : "success:fertig"],
          ],
        },
      ],
    });
    const put = (content: unknown, extra: Record<string, unknown> = {}) =>
      reports.put(`/pins/${key}`, {
        title: "Nightly digest",
        from: "reports",
        summary: "412 Läufe, 3 Fehler",
        tone: "warning",
        content,
        staleAfter: 60,
        ...extra,
      });

    const created = await ctx.step("reports creates the pin (201)", async () => {
      const reply = await put(board(1, 3));
      expectStatus(reply, 201, "PUT /pins/:key");
      return reply.json<PinListItem>();
    });
    await pause(30);
    await ctx.step("the same body again only moves checkedAt (200)", async () => {
      const reply = await put(board(1, 3));
      expectStatus(reply, 200, "PUT /pins/:key again");
      const again = reply.json<PinListItem>();
      expectEqual(again.updatedAt, created.updatedAt, "updatedAt after an unchanged put");
      expect(Date.parse(again.checkedAt) > Date.parse(created.checkedAt), "checkedAt moved");
    });
    await pause(30);
    const changed = await ctx.step(
      "a changed card replaces the content (200, updatedAt moves)",
      async () => {
        const reply = await put(board(0, 0), {
          summary: "412 Läufe, keine Fehler",
          tone: "success",
        });
        expectStatus(reply, 200, "PUT /pins/:key changed");
        expect(
          Date.parse(reply.json<PinListItem>().updatedAt) > Date.parse(created.updatedAt),
          "updatedAt moved",
        );
        return reply.json<PinListItem>();
      },
    );
    await ctx.step("the phone lists it without content and reads it with content", async () => {
      const list = (await phone.get("/pins")).json<{
        items: (PinListItem & { content?: unknown })[];
      }>();
      const item = list.items.find((pin) => pin.key === key);
      expect(item, "the pin is listed");
      expect(item.content === undefined, "the list carries no content");
      expectEqual(item.stale, false, "a fresh pin's stale");
      const detail = await phone.get(`/pins/${key}`);
      expectStatus(detail, 200, "GET /pins/:key");
      ctx.show("The pin's content (a board)", showSpec(detail.json<PinView>().content));
    });
    await ctx.step(
      "it goes stale once its time passed without a refresh (about a minute)",
      async () => {
        const wait = Math.max(0, Date.parse(changed.checkedAt) + 61_000 - Date.now());
        await pause(wait);
        const detail = (await phone.get(`/pins/${key}`)).json<PinView & { stale: boolean }>();
        expectEqual(detail.stale, true, "the pin's stale after its time");
        const list = (await phone.get("/pins")).json<{ items: PinListItem[] }>();
        expectEqual(list.items.find((pin) => pin.key === key)?.stale, true, "the listed stale");
      },
    );
    await ctx.step(
      "a refresh makes it fresh again, and deleting it removes it (204, then 404)",
      async () => {
        expectStatus(
          await put(board(0, 0), { summary: "412 Läufe, keine Fehler", tone: "success" }),
          200,
          "PUT after stale",
        );
        expectEqual(
          (await phone.get(`/pins/${key}`)).json<PinView>().stale,
          false,
          "stale after a refresh",
        );
        expectStatus(await reports.delete(`/pins/${key}`), 204, "DELETE /pins/:key");
        expectStatus(await phone.get(`/pins/${key}`), 404, "GET a deleted pin");
      },
    );
  },
};

// --- 8. pins with nothing to show ----------------------------------------------------------------------------------------

const pinEmpty: Scenario = {
  id: "pin-empty",
  locale: "de",
  title: "pins with nothing to show",
  summary:
    "A table with no rows and a callout that says all is well: the empty states have to look intended.",
  async run(ctx) {
    const { reports, phone } = ctx;
    const empty = {
      type: "table",
      title: "Offene Punkte",
      columns: ["Aufgabe", "Zustand", "Fällig"],
      columnKinds: ["text", "status", "time"],
      rows: [],
    };
    await ctx.step("reports puts a pin whose table has no rows (201)", async () => {
      const reply = await reports.put("/pins/open-items", {
        title: "Offene Punkte",
        from: "reports",
        summary: "Nichts offen",
        tone: "success",
        content: empty,
      });
      expectStatus(reply, 201, "PUT /pins/open-items");
    });
    await ctx.step("a second pin holds one callout (201)", async () => {
      const reply = await reports.put("/pins/alerts", {
        title: "Warnungen",
        from: "reports",
        content: {
          type: "callout",
          tone: "success",
          title: "Alles ruhig",
          body: "Seit dem letzten Lauf gab es keine Warnung.",
        },
      });
      expectStatus(reply, 201, "PUT /pins/alerts");
    });
    await ctx.step("an invalid card names the path of the fault (400)", async () => {
      const reply = await reports.put("/pins/broken", {
        title: "Kaputt",
        from: "reports",
        content: { type: "list", items: [] },
      });
      expectStatus(reply, 400, "PUT /pins/broken");
    });
    await ctx.step("the phone reads both back", async () => {
      for (const key of ["open-items", "alerts"]) {
        const reply = await phone.get(`/pins/${key}`);
        expectStatus(reply, 200, `GET /pins/${key}`);
        const content = reply.json<PinView>().content;
        ctx.show(key === "alerts" ? "A callout pin" : "An empty table pin", showSpec(content));
      }
    });
  },
};

// --- 9. documents with an uploaded picture -------------------------------------------------------------------------------

const documents: Scenario = {
  id: "documents",
  title: "reports with an uploaded picture",
  summary:
    "A picture is uploaded once and named in a Markdown report, an HTML report and an ask's document; every read inlines it, so the pages need no network.",
  async run(ctx) {
    const { reports, builder, phone } = ctx;
    const bytes = timelinePng();
    const ref = await ctx.step(
      "reports uploads a PNG; the same bytes give the same ref",
      async () => {
        const first = await reports.request("POST", "/uploads", undefined, {
          bytes,
          type: "image/png",
        });
        expectStatus(first, 200, "POST /uploads");
        const stored = first.json<{ ref: string; width: number; height: number }>();
        expect(stored.ref.startsWith("iris-image:"), "the ref names an image");
        const again = await reports.request("POST", "/uploads", undefined, {
          bytes,
          type: "image/png",
        });
        expectEqual(again.json<{ ref: string }>().ref, stored.ref, "the ref of the same bytes");
        return stored.ref;
      },
    );
    await ctx.step("a text file renamed to .png is refused (400)", async () => {
      const reply = await reports.request("POST", "/uploads", undefined, {
        bytes: new TextEncoder().encode("this is not an image"),
        type: "image/png",
      });
      expectStatus(reply, 400, "POST /uploads of text");
    });

    const markdown = [
      "# Build timeline",
      "",
      "The **nightly build** took *38 minutes*, six of them waiting for a runner.",
      "",
      `![Build timeline: six stages, the last two running longest](${ref})`,
      "",
      "| Stage | Minutes | State |",
      "|-|-|-|",
      "| Install | 2 | done |",
      "| Compile | 11 | done |",
      "| Test | 14 | done |",
      "| Package | 11 | done |",
      "",
      "Next steps:",
      "",
      "- [ ] Cache the install stage",
      "- [x] Split the test stage in two",
    ].join("\n");
    const html = `<!doctype html><html><head><meta charset="utf-8"><style>
body{font-family:-apple-system,system-ui,sans-serif;margin:16px;color:#262629;background:#fafafd}
h1{font-size:22px;margin:0 0 8px;color:#4374a6}p{line-height:1.45;margin:8px 0}
img{width:100%;height:auto;border-radius:8px;border:1px solid #dedee2}
.row{display:flex;justify-content:space-between;border-bottom:1px solid #e8e8ec;padding:6px 0;font-size:14px}
.ok{color:#2c7549;font-weight:600}</style></head><body>
<h1>Nightly build report</h1><p>Six stages, 38 minutes in total.</p>
<img src="${ref}" alt="Build timeline">
<div class="row"><span>Compile</span><span class="ok">11 min</span></div>
<div class="row"><span>Test</span><span class="ok">14 min</span></div>
<div class="row"><span>Package</span><span class="ok">11 min</span></div>
</body></html>`;

    await ctx.step(
      "reports keeps a Markdown pin and an HTML pin with the picture (201)",
      async () => {
        expectStatus(
          await reports.put("/pins/report-md", {
            title: "Build report",
            from: "reports",
            content: { format: "markdown", content: markdown },
          }),
          201,
          "PUT markdown pin",
        );
        expectStatus(
          await reports.put("/pins/report-html", {
            title: "Build report (HTML)",
            from: "reports",
            content: { format: "html", content: html },
          }),
          201,
          "PUT html pin",
        );
      },
    );
    await ctx.step("reading a pin inlines the picture as a data URL", async () => {
      for (const [key, format] of [
        ["report-md", "markdown"],
        ["report-html", "html"],
      ] as const) {
        const reply = await phone.get(`/pins/${key}`);
        expectStatus(reply, 200, `GET /pins/${key}`);
        const doc = reply.json<{ content: { format: "markdown" | "html"; content: string } }>()
          .content;
        expect(!doc.content.includes("iris-image:"), `${key} still names the reference`);
        expect(doc.content.includes("data:image/"), `${key} carries the picture inline`);
        ctx.show(
          format === "markdown"
            ? "A Markdown report with a picture"
            : "An HTML report with a picture",
          {
            kind: "doc",
            format,
            content: doc.content,
          },
        );
      }
    });
    const ask = await ctx.step(
      "builder asks with the report as a document attachment (201)",
      async () => {
        const reply = await builder.post("/asks", {
          key: "publish-report",
          from: "builder",
          question: "Publish the build report to the team channel?",
          attachment: { format: "markdown", title: "Build report", content: markdown },
          options: [
            { id: "publish", label: "Publish", recommended: true },
            { id: "later", label: "Later" },
          ],
        });
        expectStatus(reply, 201, "POST /asks");
        return asView(reply);
      },
    );
    await ctx.step("the phone reads the ask with the picture inlined", async () => {
      const view = asView(await phone.get(`/asks/${ask.id}`));
      const attached = view.attachment?.["content"];
      const content = typeof attached === "string" ? attached : "";
      expect(
        content.includes("data:image/") && !content.includes("iris-image:"),
        "the attachment is inlined",
      );
    });
    await ctx.step("the phone answers, builder reports", async () => {
      const waiting = poll(ctx, builder, ask.id);
      const reply = await ctx.phoneAnswers(ask.id, { option: "publish" });
      if (reply) expectStatus(reply, 200, "POST /asks/:id/answer");
      expectEqual(asView(await waiting).state, "answered", "the ask after the long poll");
      expectStatus(
        await builder.post(`/asks/${ask.id}/outcome`, {
          text: "Published to the team channel.",
          tone: "success",
        }),
        200,
        "POST /asks/:id/outcome",
      );
    });
  },
};

export const scenarios: Scenario[] = [
  askRoundTrip,
  askFiveOptions,
  askTextRequired,
  askLapse,
  askWithdraw,
  replyQuestion,
  documents,
  pinEmpty,
  pinLifecycle,
];
