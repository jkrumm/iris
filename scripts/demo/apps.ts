import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { png, timelinePng, type Rgb } from "./png";
import type { Client, Reply } from "./scenarios";

/**
 * What `make demo-apple` (scripts/demo-apps.ts) needs besides the scenarios: the content the real apps are shown, the sender's side of
 * a question, and the pictures the apps took, as the page reads them back. Written against the wire only, like the scenarios: senders
 * are `builder` and `reports`, and nothing names a real host, person or repository.
 */

export interface DemoClients {
  builder: Client;
  reports: Client;
  phone: Client;
}

/** One picture of one app in one configuration. `exhibit` is the plan page's exhibit it follows (A the Agents tab, B the cards, D a report, E the Mac window, F a memo with pictures, G Verlauf with topics). */
export interface AppShot {
  device: "iPhone" | "Mac";
  /** `de-light`, `de-dark` or `de-large` (light at an accessibility text size). */
  config: string;
  step: string;
  title: string;
  exhibit: "A" | "B" | "D" | "E" | "F" | "G" | "-";
  /** Relative to the manifest. */
  file: string;
  /** The step where the run stopped: the picture of a broken run. */
  failed?: boolean;
}

export interface AppsManifest {
  shots: AppShot[];
  /** One line per run or step that broke. The job fails when this is not empty. */
  problems: string[];
}

export interface LoadedAppShot extends AppShot {
  /** PNG bytes as base64. */
  png: string;
}

export interface AppsReport {
  shots: LoadedAppShot[];
  problems: string[];
}

/** The steps the apps walk, in page order: what each picture is called and which exhibit it follows. */
export const STEP_INFO: Record<
  string,
  { title: string; exhibit: AppShot["exhibit"]; order: number }
> = {
  "agents-open": {
    title: "The Agents tab: a question that needs you, and the pins",
    exhibit: "A",
    order: 1,
  },
  pins: { title: "The pinned cards", exhibit: "A", order: 2 },
  answered: {
    title: "Answered by tap: the card folds, the next question takes its place",
    exhibit: "B",
    order: 3,
  },
  outcome: { title: "What came of the answer, reported by the sender", exhibit: "B", order: 4 },
  report: { title: "A report, opened from its question", exhibit: "D", order: 5 },
  empty: { title: "The Agents tab with nothing to show", exhibit: "A", order: 6 },
  "window-shell": {
    title: "The Mac window on a conversation with a question, a table and a chart",
    exhibit: "E",
    order: 7,
  },
  "window-viewer": {
    title: "The Mac viewer window on the conversation's chart",
    exhibit: "E",
    order: 7.2,
  },
  "window-agents": {
    title: "The Mac window on the Agents view: the pins beside the questions",
    exhibit: "E",
    order: 7.5,
  },
  "window-library-chats": {
    title: "The Mac sidebar on Chats, the switch above the list on Chats",
    exhibit: "E",
    order: 7.6,
  },
  "window-library-transcripts": {
    title: "The Mac list switched to the transcripts",
    exhibit: "E",
    order: 7.61,
  },
  "window-library-all": {
    title: "The Mac list switched to every memo",
    exhibit: "E",
    order: 7.62,
  },
  "window-library-favorites": {
    title: "The Mac sidebar on Favorites",
    exhibit: "E",
    order: 7.63,
  },
  "window-library-archive": {
    title: "The Mac sidebar on Archive",
    exhibit: "E",
    order: 7.64,
  },
  "window-filter": {
    title: "The Mac list's filter popover: kind and state",
    exhibit: "E",
    order: 7.65,
  },
  "take-sent": {
    title: "Right after a take: the app is in its conversation, the message as sent",
    exhibit: "F",
    order: 11,
  },
  "take-streaming": {
    title: "That conversation while the reply streams in",
    exhibit: "F",
    order: 11.1,
  },
  "take-done": { title: "That conversation with the reply done", exhibit: "F", order: 11.2 },
  "call-row-off": {
    title: "The record row while the server takes no calls",
    exhibit: "F",
    order: 11.24,
  },
  "call-row-on": { title: "The record row with the call button", exhibit: "F", order: 11.26 },
  "call-idle": { title: "A call with Hermes before anything is said", exhibit: "F", order: 11.3 },
  "call-working": {
    title: "That call while Hermes works: the line of what it does and the last sentence",
    exhibit: "F",
    order: 11.4,
  },
  "call-minimized": {
    title: "That call kept running as the bar over a conversation",
    exhibit: "F",
    order: 11.5,
  },
  verlauf: { title: "Verlauf: the conversation's row", exhibit: "F", order: 7.8 },
  "posts-chats": {
    title:
      "Verlauf with a conversation an agent started: unread above the read ones, the tab's badge",
    exhibit: "F",
    order: 8.6,
  },
  "posts-thread": {
    title: "That conversation: two posts, the first with a table, and the answer",
    exhibit: "F",
    order: 8.61,
  },
  "window-posts": {
    title:
      "The Mac window on a conversation of posts: the badge, the unread row, its two posts and the answer",
    exhibit: "E",
    order: 7.72,
  },
  pictures: {
    title: "A conversation with pictures: the question sent with three pictures above it",
    exhibit: "F",
    order: 8,
  },
  details: { title: "The memo's details: model, tools and timing", exhibit: "F", order: 8.1 },
  "topics-chips": {
    title: "Verlauf with topics: the chips under the switch, by last activity",
    exhibit: "G",
    order: 9,
  },
  "topic-open": {
    title: "A topic opened: its name and the chats filed in it",
    exhibit: "G",
    order: 10,
  },
  "previews-thread": {
    title: "A conversation of posts: every artifact is a preview, the short board whole",
    exhibit: "F",
    order: 8.2,
  },
  "previews-row": {
    title: "A reply with three artifacts: one row of cards that scrolls sideways",
    exhibit: "F",
    order: 8.3,
  },
  "previews-clipped": {
    title: "A table of twelve rows: the preview is cut with a fade, a tap opens it whole",
    exhibit: "F",
    order: 8.4,
  },
  "previews-gallery": {
    title: "All artifacts: the previews in a grid, the conversation's title under each",
    exhibit: "F",
    order: 8.5,
  },
  "window-previews": {
    title: "The Mac conversation with previews: the clipped table, the row of three, the board",
    exhibit: "E",
    order: 7.7,
  },
  "window-gallery": {
    title: "The Mac artifact list: previews in an adaptive grid",
    exhibit: "E",
    order: 7.71,
  },
  FAILED: { title: "Where the run stopped", exhibit: "-", order: 99 },
};

/** The picture of a step in a language the page can show; an unknown step is shown under its own name. */
export function describeStep(step: string): {
  title: string;
  exhibit: AppShot["exhibit"];
  order: number;
} {
  return STEP_INFO[step] ?? { title: step, exhibit: "-", order: 50 };
}

export async function readAppShots(dir: string): Promise<AppsReport> {
  let manifest: AppsManifest;
  try {
    manifest = JSON.parse(await readFile(join(dir, "manifest.json"), "utf8")) as AppsManifest;
  } catch {
    return { shots: [], problems: ["no pictures of the apps: the run did not write its manifest"] };
  }
  const problems = [...manifest.problems];
  const loaded = await Promise.all(
    manifest.shots.map(async (shot) => {
      try {
        return { ...shot, png: (await readFile(join(dir, shot.file))).toString("base64") };
      } catch {
        problems.push(
          `${shot.device} ${shot.config} ${shot.step}: the picture ${shot.file} is missing`,
        );
        return undefined;
      }
    }),
  );
  return { shots: loaded.filter((shot) => shot !== undefined), problems };
}

// --- what the apps are shown ----------------------------------------------------------------------------------------------

const inSeconds = (seconds: number) => new Date(Date.now() + seconds * 1000).toISOString();
const pause = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

async function must(
  reply: Promise<Reply>,
  status: number | number[],
  what: string,
): Promise<Reply> {
  const answered = await reply;
  const accepted = Array.isArray(status) ? status : [status];
  if (!accepted.includes(answered.status)) {
    throw new Error(`${what}: expected ${accepted.join(" or ")}, got ${answered.status}`);
  }
  return answered;
}

const DEPLOY_ASK_KEY = "deploy-gate";

/**
 * The Agents tab's content: two open questions (the first is the more urgent, so the phone shows it in full and the second as a line),
 * the second with a Markdown report and a picture inside it, and two pins. German, as the owner reads it.
 */
export async function seedAgents({
  builder,
  reports,
}: DemoClients): Promise<{ deployAskId: string; reportAskId: string }> {
  await must(
    builder.post("/asks", {
      key: DEPLOY_ASK_KEY,
      from: "builder",
      question: "Build 1742 jetzt produktiv nehmen oder bis zum Wartungsfenster halten?",
      context: [
        "Alle **412 Prüfungen** sind auf dem Release-Zweig bestanden. Der Build ändert den *Neuversuch beim Hochladen* und fügt zwei Texte hinzu.",
        "",
        "- Die Migration `2026_12_add_run_state` ist additiv",
        "- Der Rollout dauert etwa vier Minuten, ohne Ausfall",
        "- Zurück geht es mit einem Befehl: `make rollback BUILD=1741`",
      ].join("\n"),
      attachment: {
        type: "table",
        title: "Läufe dieses Builds",
        columns: ["Job", "Zustand", "Dauer (s)"],
        columnKinds: ["text", "status", "number"],
        rows: [
          ["Lint", "success:bestanden", 38],
          ["Unit-Tests", "success:bestanden", 214],
          ["Smoke-Test", "warning:wiederholt", 87],
        ],
      },
      options: [
        {
          id: "deploy",
          label: "Jetzt ausrollen",
          detail: "Startet den Rollout, etwa vier Minuten.",
          recommended: true,
        },
        {
          id: "window",
          label: "Bis zum Wartungsfenster halten",
          detail: "Build 1741 bleibt bis 22:00 live.",
        },
        {
          id: "discard",
          label: "Build verwerfen",
          detail: "Lässt sich nicht zurücknehmen.",
          destructive: true,
        },
      ],
      text: "optional",
      fallback: { option: "window", at: inSeconds(90 * 60) },
      expiresAt: inSeconds(2 * 60 * 60),
    }),
    201,
    "POST /asks (deploy)",
  );

  const uploaded = await must(
    reports.request("POST", "/uploads", undefined, { bytes: timelinePng(), type: "image/png" }),
    200,
    "POST /uploads",
  );
  const ref = uploaded.json<{ ref: string }>().ref;
  const report = [
    "# Build-Zeitleiste",
    "",
    "Der **nächtliche Build** dauerte *38 Minuten*, sechs davon im Warten auf einen Runner.",
    "",
    `![Build-Zeitleiste: vier Stufen nacheinander, die längste ist Testen](${ref})`,
    "",
    "*Eine Zeile je Stufe, in der Reihenfolge der Tabelle. Ein längerer Balken heißt eine längere Stufe.*",
    "",
    "| Stufe | Minuten | Zustand |",
    "|-|-|-|",
    "| Installieren | 2 | fertig |",
    "| Kompilieren | 11 | fertig |",
    "| Testen | 14 | fertig |",
    "| Paketieren | 11 | fertig |",
  ].join("\n");
  await must(
    reports.post("/asks", {
      key: "publish-report",
      from: "reports",
      question: "Den Build-Bericht an den Team-Kanal schicken?",
      context:
        "Der Bericht fasst den nächtlichen Build zusammen. Im Team-Kanal sehen ihn alle, ein Senden lässt sich nicht zurückholen.",
      attachment: { format: "markdown", title: "Build-Bericht", content: report },
      options: [
        { id: "publish", label: "Senden", detail: "Geht an das ganze Team.", recommended: true },
        { id: "later", label: "Später", detail: "Der Bericht bleibt hier liegen." },
      ],
      fallback: { option: "later", at: inSeconds(150 * 60) },
      expiresAt: inSeconds(3 * 60 * 60),
    }),
    201,
    "POST /asks (report)",
  );

  await seedPins({ builder, reports });

  const list = (await builder.get("/asks?state=open")).json<{
    items: { id: string; from: string }[];
  }>().items;
  const deployAsk = list.find((item) => item.from === "builder");
  const reportAsk = list.find((item) => item.from === "reports");
  if (!deployAsk || !reportAsk) throw new Error("the seeded questions are not both open");
  return { deployAskId: deployAsk.id, reportAskId: reportAsk.id };
}

/** A timed series: `points` instants, `stepHours` apart, the last one now. */
function instants(points: number, stepHours: number): string[] {
  const now = Date.now();
  return Array.from({ length: points }, (_, index) =>
    new Date(now - (points - 1 - index) * stepHours * 3_600_000).toISOString(),
  );
}

/** The two pins of the Agents tab, in the shape of the ones people keep: a usage board (meter rows with a time column, a chart under them) and a progress board (three figures, programs with a progress row each). */
export async function seedPins({ builder, reports }: Pick<DemoClients, "builder" | "reports">) {
  const usage = {
    type: "board",
    blocks: [
      {
        type: "meters",
        columns: ["5 Stunden", "Woche", "frei in"],
        rows: [
          {
            label: "builder",
            tone: "info",
            cells: [{ text: "ohne Limit" }, { value: 0.01, text: "1 %" }],
            time: inSeconds(6 * 24 * 3600),
          },
          {
            label: "reports",
            tone: "success",
            cells: [
              { value: 0.48, text: "48 %" },
              { value: 0.07, text: "7 %" },
            ],
            time: inSeconds(20 * 60),
          },
          {
            label: "digest",
            tone: "warning",
            cells: [
              { value: 0.29, text: "29 %" },
              { value: 0.22, text: "22 %" },
            ],
            time: inSeconds(2 * 3600),
          },
        ],
      },
      {
        type: "chart",
        kind: "line",
        x: instants(14, 12),
        xKind: "time",
        unit: "%",
        legend: false,
        series: [
          {
            name: "builder",
            tone: "info",
            values: [14, 14, 14, 15, 15, 16, 16, 17, 19, 25, 38, 60, 88, 2],
          },
          {
            name: "reports",
            tone: "success",
            values: [12, 15, 25, 40, 42, 42, 42, 43, 43, 43, 44, 60, 72, 80],
          },
          {
            name: "digest",
            tone: "warning",
            values: [45, 70, 95, 100, 100, 100, 100, 3, 2, 2, 2, 3, 10, 22],
          },
        ],
      },
    ],
  };
  await must(
    reports.put("/pins/usage", {
      title: "Kontingent",
      from: "reports",
      summary: "reports 48 % in 5 Stunden",
      tone: "warning",
      content: usage,
      staleAfter: 6 * 60 * 60,
    }),
    [200, 201],
    "PUT /pins/usage",
  );

  const progress = {
    type: "board",
    blocks: [
      {
        type: "stat",
        items: [
          { label: "fertig in 24 h", value: 309 },
          { label: "laufen gerade", value: 16 },
          { label: "Arbeit reicht noch", value: 1, unit: "Std." },
        ],
      },
      {
        type: "meters",
        rows: [
          {
            label: "Wochenbericht",
            tone: "warning",
            note: "wartet auf dich",
            cells: [{ value: 0.95, text: "166/174" }],
          },
          {
            label: "Mobile Release",
            tone: "info",
            note: "1 läuft, 7 folgen",
            cells: [{ value: 0.79, text: "31/39" }],
          },
          {
            label: "Datenmigration",
            tone: "info",
            note: "nächster Schritt 28. Dez.",
            cells: [{ value: 0.93, text: "43/46" }],
          },
          {
            label: "Dokumentation",
            tone: "neutral",
            note: "wartet auf Vorarbeit",
            cells: [{ value: 0, text: "0/20" }],
          },
        ],
      },
    ],
  };
  await must(
    builder.put("/pins/factory", {
      title: "Fabrik",
      from: "builder",
      summary: "16 laufen gerade",
      tone: "info",
      content: progress,
      staleAfter: 6 * 60 * 60,
    }),
    [200, 201],
    "PUT /pins/factory",
  );
}

/**
 * The Mac's content: one conversation whose reply holds a question, a table, a chart and a report, as a Hermes reply does (the fake Hermes
 * answers a memo that opens with an `iris-ask` fence with that fence). Resolves to the memo's id once it is notified.
 */
export async function seedMemo({ phone }: DemoClients): Promise<string> {
  const ask = JSON.stringify({
    question: "Soll ich den Kostenbericht jetzt an das Team schicken?",
    context:
      "Der Bericht ist fertig: **412 Läufe**, davon 3 mit Fehlern. Die Gesamtkosten liegen **7 % über dem Vormonat**.",
    options: [
      { id: "send", label: "Ja, senden", recommended: true, detail: "Geht an das ganze Team." },
      { id: "hold", label: "Erst Anna fragen", detail: "Der Bericht bleibt bei dir." },
    ],
    text: "optional",
  });
  const table = JSON.stringify({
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
  const chart = JSON.stringify({
    type: "chart",
    kind: "bar",
    title: "Kosten pro Monat",
    x: ["Oktober", "November", "Dezember"],
    unit: "€",
    series: [{ name: "Kosten", values: [2610, 2740, 2873] }],
  });
  const text = [
    "```iris-ask",
    ask,
    "```",
    "",
    "```iris-show",
    table,
    "```",
    "",
    "```iris-show",
    chart,
    "```",
    "",
    '```iris-doc title="Kostenbericht" format=markdown',
    "# Kostenbericht",
    "",
    "Die Kosten liegen **7 % über dem Vormonat**; der größte Posten ist die Plattform.",
    "```",
  ].join("\n");
  const id = crypto.randomUUID();
  await must(
    phone.post("/memos/text", { id, mode: "hermes", startedAt: new Date().toISOString(), text }),
    202,
    "POST /memos/text",
  );
  await must(phone.get(`/memos/${id}/result?wait=30`), 200, "GET /memos/:id/result");
  const state = (await phone.get(`/memos/${id}`)).json<{ state: string }>().state;
  if (state !== "notified") throw new Error(`the demo memo is ${state}, not notified`);
  return id;
}

/**
 * The Mac library's content beside the demo memo: a transcript, the demo memo marked as a favorite and one archived chat, so no
 * sidebar entry and no value of the list's switch is empty.
 */
export async function seedMacLibrary({ phone }: DemoClients, favorite: string): Promise<void> {
  const typed = async (mode: "hermes" | "transcribe", text: string): Promise<string> => {
    const id = crypto.randomUUID();
    await must(
      phone.post("/memos/text", { id, mode, startedAt: new Date().toISOString(), text }),
      202,
      "POST /memos/text",
    );
    await must(phone.get(`/memos/${id}/result?wait=30`), 200, "GET /memos/:id/result");
    return id;
  };
  await typed("transcribe", "Notiz für morgen: den Kostenbericht noch einmal gegenlesen.");
  const archived = await typed("hermes", "Welche Termine stehen nächste Woche an?");
  await must(
    phone.request("PATCH", `/memos/${archived}`, { archived: true }),
    200,
    "PATCH /memos/:id",
  );
  await must(
    phone.request("PATCH", `/memos/${favorite}`, { favorite: true }),
    200,
    "PATCH /memos/:id",
  );
}

/** Three flat pictures with a lighter band each, so a grid and its crop show. */
const PICTURE_COLORS: Rgb[] = [
  [64, 115, 217],
  [217, 115, 64],
  [77, 179, 102],
];

/**
 * The pictures' content: a memo the phone sent with three pictures (uploaded first, as the app does), notified by the fake Hermes.
 * Resolves to the memo's id.
 */
export async function seedPictures({ phone }: DemoClients): Promise<string> {
  const refs: string[] = [];
  for (const [red, green, blue] of PICTURE_COLORS) {
    const bytes = png(480, 320, (_x, y): Rgb =>
      y > 100 && y < 160 ? [255, 255, 255] : [red, green, blue],
    );
    const uploaded = await must(
      phone.request("POST", "/uploads", undefined, { bytes, type: "image/png" }),
      200,
      "POST /uploads",
    );
    refs.push(uploaded.json<{ ref: string }>().ref);
  }
  const id = crypto.randomUUID();
  await must(
    phone.post("/memos/text", {
      id,
      mode: "hermes",
      startedAt: new Date().toISOString(),
      text: "Bitte lege diese drei Entwürfe zum Kostenbericht ab.",
      images: refs,
      language: "de",
    }),
    202,
    "POST /memos/text",
  );
  await must(phone.get(`/memos/${id}/result?wait=30`), 200, "GET /memos/:id/result");
  const memo = (await phone.get(`/memos/${id}`)).json<{ state: string; images?: unknown[] }>();
  if (memo.state !== "notified") throw new Error(`the demo memo is ${memo.state}, not notified`);
  if (memo.images?.length !== 3) throw new Error("the demo memo does not list its three pictures");
  return id;
}

/**
 * The topics' content: three topics, two chats filed in "Japan" and one in "Haus" (each created into its topic, as the app's record buttons
 * do), notified by the fake Hermes. Resolves to the topics' ids by name.
 */
export async function seedTopics({ phone }: DemoClients): Promise<Record<string, string>> {
  const topics: Record<string, string> = {};
  for (const [name, emoji] of [
    ["Japan", "🗾"],
    ["Haus", "🏠"],
    ["Garten", "🌱"],
  ] as const) {
    const reply = await must(phone.post("/topics", { name, emoji }), 201, "POST /topics");
    topics[name] = reply.json<{ id: string }>().id;
  }
  for (const [topic, text] of [
    ["Japan", "Welche Route durch Japan passt für zwei Wochen im April?"],
    ["Japan", "Wie weit im Voraus sollte ich Hotels in Kyoto buchen?"],
    ["Haus", "Was kostet ein neues Dach für ein Haus mit hundert Quadratmetern?"],
  ] as const) {
    const id = crypto.randomUUID();
    await must(
      phone.post("/memos/text", {
        id,
        mode: "hermes",
        startedAt: new Date().toISOString(),
        text,
        topicId: topics[topic],
      }),
      202,
      "POST /memos/text",
    );
    await must(phone.get(`/memos/${id}/result?wait=30`), 200, "GET /memos/:id/result");
    const state = (await phone.get(`/memos/${id}`)).json<{ state: string }>().state;
    if (state !== "notified") throw new Error(`the demo memo is ${state}, not notified`);
  }
  return topics;
}

const fence = (info: string, body: string) => ["```" + info, body, "```"].join("\n");

/**
 * The previews' content: one standing conversation of three posts, each a reply shape that the previews treat differently: a table of
 * twelve rows (cut, with a fade), three artifacts side by side (one row of cards), and a short meters board (shown whole). Resolves to
 * the id of the post with the three artifacts.
 */
export async function seedPreviews({ reports }: Pick<DemoClients, "reports">): Promise<string> {
  const days = Array.from({ length: 12 }, (_, index) => {
    const day = String(index + 1).padStart(2, "0");
    const runs = 38 + ((index * 7) % 23);
    return [`${day}. Dez.`, runs, index % 5 === 3 ? 2 : 0, 180 + ((index * 13) % 64)];
  });
  const table = {
    type: "table",
    title: "Läufe der letzten zwölf Tage",
    columns: ["Tag", "Läufe", "Fehler", "Dauer (s)"],
    columnKinds: ["text", "number", "number", "number"],
    rows: days,
  };
  const chart = {
    type: "chart",
    kind: "bar",
    title: "Kosten pro Monat",
    x: ["Oktober", "November", "Dezember"],
    unit: "€",
    series: [{ name: "Kosten", values: [2610, 2740, 2873] }],
  };
  const costs = {
    type: "table",
    title: "Kosten pro Bereich",
    columns: ["Bereich", "Läufe", "Kosten"],
    columnKinds: ["text", "number", "number"],
    rows: [
      ["Plattform", 212, 1840.5],
      ["Suche", 96, 620],
      ["Integrationen", 104, 412.25],
    ],
  };
  const meters = {
    type: "board",
    title: "Kontingent",
    blocks: [
      {
        type: "meters",
        columns: ["5 Stunden", "Woche"],
        rows: [
          {
            label: "builder",
            tone: "info",
            cells: [{ text: "ohne Limit" }, { value: 0.01, text: "1 %" }],
          },
          {
            label: "reports",
            tone: "success",
            cells: [
              { value: 0.48, text: "48 %" },
              { value: 0.07, text: "7 %" },
            ],
          },
          {
            label: "digest",
            tone: "warning",
            cells: [
              { value: 0.29, text: "29 %" },
              { value: 0.22, text: "22 %" },
            ],
          },
        ],
      },
    ],
  };
  const report = [
    "# Wochenbericht",
    "",
    "Die Woche war **ruhig**: zwei Prüfungen abgeschlossen, die Kosten liegen **7 % über dem Vormonat**.",
    "",
    "- Der größte Posten ist die Plattform",
    "- Die Suche blieb unter dem Plan",
  ].join("\n");
  const post = async (body: string): Promise<string> => {
    const reply = await must(
      reports.post("/posts", {
        from: "reports",
        title: "Wochenauswertung",
        conversation: "wochenauswertung",
        notify: "quiet",
        body,
      }),
      201,
      "POST /posts",
    );
    return reply.json<{ id: string }>().id;
  };
  await post(
    ["Die Läufe der letzten zwölf Tage:", "", fence("iris-show", JSON.stringify(table))].join("\n"),
  );
  const row = await post(
    [
      "Drei Blicke auf die Kosten:",
      "",
      fence("iris-show", JSON.stringify(chart)),
      "",
      fence("iris-show", JSON.stringify(costs)),
      "",
      fence('iris-doc title="Wochenbericht" format=markdown', report),
    ].join("\n"),
  );
  await post(
    ["Und das Kontingent heute:", "", fence("iris-show", JSON.stringify(meters))].join("\n"),
  );
  return row;
}

/**
 * A conversation an agent started: two posts (the first with a table) and the owner's answer to them. The posts are sent quiet, so the
 * conversation stays unread until a device opens it. Resolves to the id of the first post, which names the conversation.
 */
export async function seedPosts({
  reports,
  phone,
}: Pick<DemoClients, "reports" | "phone">): Promise<string> {
  const table = {
    type: "table",
    title: "Kosten pro Bereich",
    columns: ["Bereich", "Läufe", "Kosten"],
    columnKinds: ["text", "number", "number"],
    rows: [
      ["Plattform", 212, 1840.5],
      ["Suche", 96, 620],
      ["Integrationen", 104, 412.25],
    ],
  };
  const send = async (body: string) => {
    const reply = await must(
      reports.post("/posts", {
        from: "Berichte",
        title: "Kosten der Woche",
        conversation: "kosten-der-woche",
        notify: "quiet",
        body,
      }),
      201,
      "POST /posts",
    );
    return reply.json<{ id: string; conversationId: string }>();
  };
  const first = await send(
    ["Die Woche ist ausgewertet.", "", fence("iris-show", JSON.stringify(table))].join("\n"),
  );
  await send("Ein Nachtrag: der zweite Lauf ist auch durch.");
  const id = crypto.randomUUID();
  await must(
    phone.post("/memos/text", {
      id,
      mode: "hermes",
      startedAt: new Date().toISOString(),
      text: "Warum ist die Plattform so teuer?",
      threadId: first.conversationId,
    }),
    202,
    "POST /memos/text",
  );
  await must(phone.get(`/memos/${id}/result?wait=30`), 200, "GET /memos/:id/result");
  return first.id;
}

/** What the sender does once a question is answered: reports what came of it, shortly after (the phone shows it on the answered card). */
export interface Responder {
  /** Resolves when the sender has reported, or when stopped. */
  done: Promise<void>;
  stop(): void;
}

export function reportWhenAnswered(
  sender: Client,
  askId: string,
  outcome: { text: string; tone: string },
): Responder {
  const state = { stopped: false };
  const done = (async () => {
    while (!state.stopped) {
      const reply = await sender.get(`/asks/${askId}?wait=5`).catch(() => undefined);
      if (!reply || reply.status !== 200) {
        await pause(500);
        continue;
      }
      if (reply.json<{ state: string }>().state === "open") continue;
      await pause(1_500);
      await sender.post(`/asks/${askId}/outcome`, outcome).catch(() => undefined);
      return;
    }
  })();
  return {
    done,
    stop() {
      state.stopped = true;
    },
  };
}
