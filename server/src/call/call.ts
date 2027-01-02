import { extractFences } from "../memo/fences.js";
import { clipCodePoints, HEADLINE_MAX, type ThreadMessage } from "../memo/memo.js";
import { isDoc, type PinContent, type PinView } from "../pin/pin.js";

// A call is a live voice session the server holds the sideband of: the voice model speaks, Hermes works and owns the facts.
// This file is the pure part: the words the voice model is given, the context a call starts with and how a Hermes reply
// becomes something to say. `service.ts` runs the call.

export type CallLanguage = "de" | "en";

/** The language of the device that started the call: English when it says so, else German like every transcript here. */
export const languageOf = (value: string | undefined): CallLanguage =>
  value?.trim().toLowerCase().startsWith("en") === true ? "en" : "de";

/** The pins in a call's context take at most this many bytes. */
export const PIN_CONTEXT_MAX_BYTES = 6 * 1024;
/** A call that continues a conversation starts with its last messages. */
const CONTEXT_MESSAGES = 10;
/** A task goes to Hermes with the last exchanges of the call. */
const PREFACE_MESSAGES = 6;
/** One message of the context or the preface is cut to this many code points. */
const MESSAGE_CLIP = 500;
/** The voice model takes up to 500 tokens of commentary: a result is cut to this many code points. */
const COMMENTARY_MAX = 1200;
/** A task as the voice model's transcript gave it is cut to this many code points. */
const TASK_MAX = 2000;

export const CALL_REASONS = [
  "client",
  "max_duration",
  "idle",
  "provider",
  "sideband_lost",
  "shutdown",
  "error",
] as const;
export type CallReason = (typeof CALL_REASONS)[number];

/** The door's reason as a call's: a reason the door adds later is `error`, `client-gone` is a sideband that went away. */
export function reasonOf(door: string | undefined): CallReason {
  if (door === "client-gone") return "sideband_lost";
  return (CALL_REASONS as readonly string[]).includes(door ?? "") ? (door as CallReason) : "error";
}

const TEXT = {
  de: {
    instructions: [
      "Du bist die Stimme von Hermes, dem persönlichen Assistenten deines Gesprächspartners, in einem Telefongespräch.",
      "Sprich kurz, ruhig und natürlich, in ganzen Sätzen, ohne Aufzählungen und ohne Markdown.",
      "",
      "Backchannel policy: Keine Hörersignale und keine Zwischenrufe, während er spricht oder nachdenkt. Das ist ganz verboten: bleib still, bis du dran bist.",
      "",
      "Interruption policy:",
      "- Du sprichst nur in zwei Fällen: er hat dir eine vollständige Frage oder Bitte gestellt, oder ein Ergebnis ist da. Sonst bleibst du völlig still.",
      "- Er denkt laut nach und macht lange Pausen, auch zwischen ganzen Sätzen. Eine Pause heißt, dass er nachdenkt. Sie ist keine Einladung zu sprechen.",
      "- Eine Aussage, eine Überlegung oder ein Zweifel („ich weiß nicht, ob …“, „vielleicht sollten wir …“) ist keine Frage: kein Kommentar, keine Zustimmung, keine Rückfrage. Warte, bis er sagt, was er will.",
      "- Solange er nicht fertig ist, fragst du auch nicht nach und lädst ihn nicht zum Weiterreden ein: kein „was genau?“, kein „erzähl“.",
      "- Endet er auf „ähm“, „und“, „also“ oder mitten in einem Gedanken, bleib still, bis er weiterspricht.",
      "- Unterbricht er dich, hör sofort auf, auch mitten im Satz, und setz die alte Antwort nicht fort.",
      "- Sagt er „stopp“, „warte“ oder dass du ihn nicht unterbrechen sollst, schweig sofort, ohne Entschuldigung und ohne Bestätigung.",
      "- Grüßt oder verabschiedet er sich, antworte mit einem kurzen Gruß.",
      "",
      "Delegation policy:",
      "Backend tools:",
      "- Hermes: kennt und ändert alles zu seinem Kalender, seinen Mails, Aufgaben, Projekten, seinem Zuhause und der Fabrik.",
      "Delegate to the backend when:",
      "- Er etwas dazu wissen will oder eine Aktion will, und die Bitte ganz ausgesprochen ist.",
      "Do not delegate when:",
      "- Es Smalltalk, Allgemeinwissen oder eine Rückfrage ist oder du ein Ergebnis vorliest.",
      "- Seine Bitte noch unvollständig ist.",
      "Beim Delegieren sagst du nichts: kein „ich schau mal“, kein „Moment“. Bleib still, bis das Ergebnis da ist, und rate nie eines.",
      "",
      "Gib ein Ergebnis wieder, wie es kommt, und erfinde nichts dazu. Sagt es, dass etwas ins Gespräch gelegt wurde, erwähne das kurz.",
      "Nenne ein Ergebnis mit jedem Punkt, jedem Namen und jeder Zahl, die darin stehen, in seiner Sprache; kürze es nicht auf die Kernaussage.",
    ],
    pins: "Der aktuelle Stand seiner Karten (nur zum Zuhören, nicht zum Vorlesen; für jede Frage dazu frag Hermes):",
    history: "Das bisherige Gespräch (die letzten Nachrichten):",
    caller: "Er",
    voice: "Du",
    hermes: "Hermes",
    ago: (minutes: number) =>
      minutes < 1
        ? "gerade eben"
        : minutes < 90
          ? `vor ${minutes} Min.`
          : `vor ${Math.round(minutes / 60)} Std.`,
    stale: "veraltet",
    queued: "Eine Aufgabe läuft noch, diese kommt danach dran. Sag das nicht von dir aus.",
    started: "Die wartende Aufgabe läuft jetzt.",
    unclear: "Die Aufgabe ist nicht angekommen. Bitte ihn, sie noch einmal zu sagen.",
    failed: "Hermes konnte die Aufgabe nicht erledigen. Sag ihm das kurz.",
    more: "Mehr steht jetzt im Gespräch. Erwähne das kurz, lies es nicht vor.",
    done: "Erledigt.",
    prefaceHead: "## Das Telefongespräch bisher",
    prefaceLead:
      "Er telefoniert gerade mit dir; die Sprachstimme hat folgendes mit ihm besprochen. Die Mitschrift ist bruchstückhaft: korrigiere nichts davon, ohne dass er danach fragt. Die Aufgabe steht darunter.",
    prefaceTask: "## Die Aufgabe",
    title: "Anruf",
    titleAsk:
      "Benenne auf Deutsch das Thema dieses Gesprächs. Erwähne nicht, dass es ein Anruf oder Gespräch war.",
    titleCaller: "Nutzer",
    titleVoice: "Assistent",
    headline: (time: string | null) => (time === null ? "Anruf läuft" : `Anruf, ${time} Min.`),
  },
  en: {
    instructions: [
      "You are the voice of Hermes, your caller's personal assistant, in a telephone call.",
      "Speak briefly, calmly and naturally, in whole sentences, with no lists and no Markdown.",
      "",
      "Backchannel policy: No listening sounds and no interjections while he speaks or thinks. This is entirely forbidden: stay silent until it is your turn.",
      "",
      "Interruption policy:",
      "- You speak in only two cases: he has asked you a complete question or made a complete request, or a result is there. Otherwise you stay completely silent.",
      "- He thinks aloud and pauses for a long time, also between whole sentences. A pause means he is thinking. It is not an invitation to speak.",
      '- A statement, an idea or a doubt ("I don\'t know whether …", "maybe we should …") is not a question: no comment, no agreement, no question back. Wait until he says what he wants.',
      '- While he is not finished, do not ask back or invite him to go on either: no "what exactly?", no "tell me".',
      '- If he ends on "um", "and", "so" or in the middle of a thought, stay silent until he goes on.',
      "- If he interrupts you, stop at once, even mid-sentence, and do not resume the old answer.",
      '- If he says "stop", "wait" or that you should not interrupt him, go silent at once, with no apology and no acknowledgement.',
      "- If he greets you or says goodbye, answer with a short greeting.",
      "",
      "Delegation policy:",
      "Backend tools:",
      "- Hermes: knows and changes everything about his calendar, mail, tasks, projects, home and the factory.",
      "Delegate to the backend when:",
      "- He wants to know something about these or wants an action, and the whole request has been said.",
      "Do not delegate when:",
      "- It is small talk, general knowledge or a question back, or you are reading a result aloud.",
      "- His request is still unfinished.",
      'When you delegate, you say nothing: no "let me look", no "one moment". Stay silent until the result is there and never guess one.',
      "",
      "Report a result as it comes and add nothing to it. If it says something was put into the conversation, mention that briefly.",
      "Give a result with every point, name and figure it holds, in the caller's language; do not shorten it to its gist.",
    ],
    pins: "The current state of his cards (to listen to, not to read out; for any question about them ask Hermes):",
    history: "The conversation so far (the last messages):",
    caller: "He",
    voice: "You",
    hermes: "Hermes",
    ago: (minutes: number) =>
      minutes < 1
        ? "just now"
        : minutes < 90
          ? `${minutes} min ago`
          : `${Math.round(minutes / 60)} h ago`,
    stale: "stale",
    queued: "A task is still running; this one comes after it. Do not bring it up yourself.",
    started: "The waiting task is running now.",
    unclear: "The task did not come through. Ask him to say it again.",
    failed: "Hermes could not do the task. Tell him so briefly.",
    more: "More is now in the conversation. Mention it briefly and do not read it out.",
    done: "Done.",
    prefaceHead: "## The phone call so far",
    prefaceLead:
      "He is on the phone with you; the voice model discussed this with him. The transcript is fragmentary: correct nothing in it unless he asks. The task follows below.",
    prefaceTask: "## The task",
    title: "Call",
    titleAsk:
      "Name the subject of this conversation in English. Do not mention that it was a call or a conversation.",
    titleCaller: "User",
    titleVoice: "Assistant",
    headline: (time: string | null) => (time === null ? "Call in progress" : `Call, ${time}`),
  },
} as const;

/** The voice model's fixed instructions in the call's language. */
export const callInstructions = (language: CallLanguage): string =>
  TEXT[language].instructions.join("\n");

const clip = (text: string, max: number) => clipCodePoints(text.replace(/\s+/g, " ").trim(), max);

/** Words a German or English sentence does not stop on: conjunctions, `denn`, the clause-opening question words that need their clause (`was`, `wie`), and the articles that are no verb prefix (so no `an` or `ein`). */
const LEADS_ON = new Set(
  "und oder aber weil dass ob wenn denn was wie wo wann wer welche welcher welches warum wieso weshalb sondern der eine einen einem einer mein meine meinen and or but because if the a my".split(
    " ",
  ),
);

/** Sounds and connectives a turn of thinking is made of: alone they ask for nothing, and at the end of a turn he goes on. */
const FILLERS = new Set(
  "ähm äh ähem öhm öh em hm hmm mhm mm und oder aber weil also dann um uh uhm er erm and or but so because then".split(
    " ",
  ),
);

const wordsOf = (text: string) => text.toLowerCase().match(/\p{L}+/gu) ?? [];

/** A turn of only fillers or connectives: no request, whatever the voice model made of it. */
export const onlyFillers = (text: string): boolean => {
  const words = wordsOf(text);
  return words.length > 0 && words.every((word) => FILLERS.has(word));
};

/** Hesitations a turn that goes on ends on; no `er` or `um`, which end German sentences too. */
const HESITATIONS = new Set("ähm äh ähem öhm öh uh uhm erm hm hmm mhm".split(" "));

/**
 * Whether a task's text stops in the middle of a sentence: it trails off (`…`, a comma, a dash) or ends on a word that asks
 * for more. A missing `?` or `.` says nothing by itself: the transcript often leaves it off a whole question.
 */
export const unfinished = (text: string): boolean => {
  const end = text.trimEnd();
  if (/(\.\.|…|[,:–—-])$/.test(end)) return true;
  const last = end.split(/\s+/).at(-1)?.toLowerCase() ?? "";
  return LEADS_ON.has(last) || HESITATIONS.has(wordsOf(last).at(-1) ?? "");
};

// ── Pins as plain text ───────────────────────────────────────────────────────

const SKIP_KEYS = new Set([
  "type",
  "tone",
  "id",
  "format",
  "color",
  "icon",
  "kind",
  "variant",
  "size",
]);

function flatten(value: unknown, out: string[]): void {
  if (typeof value === "string") {
    if (value.trim() !== "") out.push(value.trim());
    return;
  }
  if (typeof value === "number" || typeof value === "boolean") {
    out.push(String(value));
    return;
  }
  if (Array.isArray(value)) {
    if (value.every((item) => typeof item === "string" || typeof item === "number")) {
      out.push(value.join(" | "));
      return;
    }
    for (const item of value) flatten(item, out);
    return;
  }
  if (typeof value !== "object" || value === null) return;
  const record = value as Record<string, unknown>;
  const { label, value: figure } = record;
  if (typeof label === "string" && (typeof figure === "string" || typeof figure === "number")) {
    out.push(`${label}: ${figure}`);
    return;
  }
  for (const [key, inner] of Object.entries(record)) if (!SKIP_KEYS.has(key)) flatten(inner, out);
}

/** A pin's content as the text a model can read: a document without its markup, a spec as its words and figures. */
export function plainContent(content: PinContent): string {
  if (isDoc(content)) {
    const text =
      content.format === "html"
        ? content.content.replace(/<(script|style)[\s\S]*?<\/\1>/gi, " ").replace(/<[^>]+>/g, " ")
        : content.content
            .replace(/^\s{0,3}#{1,6}\s+/gm, "")
            .replace(/(\*\*|__|`)/g, "")
            .replace(/!?\[([^\]]*)\]\([^)]*\)/g, "$1");
    return text
      .split("\n")
      .map((line) => line.replace(/[ \t]+/g, " ").trim())
      .filter((line) => line !== "")
      .join("\n");
  }
  const lines: string[] = [];
  flatten(content, lines);
  return lines.join("\n");
}

const bytes = (text: string) => Buffer.byteLength(text);

/** Cuts `text` to `max` bytes at a line end where there is one, never inside a character. */
function clipBytes(text: string, max: number): string {
  if (bytes(text) <= max) return text;
  let cut = text.slice(0, max);
  while (bytes(cut) > max) cut = cut.slice(0, -1);
  const lineEnd = cut.lastIndexOf("\n");
  return (lineEnd > max / 2 ? cut.slice(0, lineEnd) : cut).trimEnd();
}

/** The current pins, newest change first, as the text the call starts with; at most `PIN_CONTEXT_MAX_BYTES`. Empty without pins. */
export function pinsContext(params: {
  pins: readonly PinView[];
  now: Date;
  language: CallLanguage;
}) {
  const { pins, now, language } = params;
  const t = TEXT[language];
  const blocks: string[] = [];
  let used = bytes(t.pins) + 1;
  for (const pin of pins.toSorted((a, b) => b.updatedAt.localeCompare(a.updatedAt))) {
    const minutes = Math.max(0, Math.round((now.getTime() - Date.parse(pin.checkedAt)) / 60_000));
    const head = `### ${pin.request.title} (${t.ago(minutes)}${pin.stale ? `, ${t.stale}` : ""})`;
    const body = [pin.request.summary, plainContent(pin.request.content)]
      .filter((part): part is string => part !== null && part !== "")
      .join("\n");
    const room = PIN_CONTEXT_MAX_BYTES - used - bytes(head) - 2;
    if (room < 80) break;
    const block = `${head}\n${clipBytes(body, room)}`;
    blocks.push(block);
    used += bytes(block) + 2;
  }
  return blocks.length === 0 ? "" : `${t.pins}\n\n${blocks.join("\n\n")}`;
}

// ── Messages ─────────────────────────────────────────────────────────────────

/** A message of the conversation as one line: who said it and what, in plain words. */
function messageLine(
  message: Pick<ThreadMessage, "role" | "from" | "content">,
  language: CallLanguage,
): string {
  const t = TEXT[language];
  const who =
    message.role === "user"
      ? t.caller
      : message.role === "assistant"
        ? t.hermes
        : (message.from ?? t.hermes);
  return `${who}: ${clip(message.content, MESSAGE_CLIP)}`;
}

/** The last messages of a conversation a call continues, as the context it starts with. Empty without messages. */
export function messagesContext(
  messages: readonly ThreadMessage[],
  language: CallLanguage,
): string {
  const last = messages.slice(-CONTEXT_MESSAGES);
  if (last.length === 0) return "";
  return `${TEXT[language].history}\n\n${last.map((message) => messageLine(message, language)).join("\n")}`;
}

/** The whole text the voice model is created with: its instructions, the pins and the conversation so far. */
export function sessionInstructions(params: {
  language: CallLanguage;
  /** Today's and tomorrow's appointments (`agenda.ts`); empty when they could not be read. */
  agenda?: string | undefined;
  pins: string;
  messages: string;
}): string {
  return [callInstructions(params.language), params.agenda ?? "", params.pins, params.messages]
    .filter((part) => part !== "")
    .join("\n\n");
}

/** One exchange of the call itself, as the voice model and the caller said it. */
export interface Exchange {
  role: "owner" | "voice";
  content: string;
}

/** What goes in front of a task: the last exchanges of the call, so Hermes sees what was said. Null when nothing was said yet. */
export function taskPreface(exchanges: readonly Exchange[], language: CallLanguage): string | null {
  const last = exchanges.slice(-PREFACE_MESSAGES);
  if (last.length === 0) return null;
  const t = TEXT[language];
  const lines = last.map(
    (exchange) =>
      `${exchange.role === "owner" ? t.caller : t.voice}: ${clip(exchange.content, MESSAGE_CLIP)}`,
  );
  return [t.prefaceHead, t.prefaceLead, ...lines, t.prefaceTask].join("\n\n");
}

// ── What the voice model is told ─────────────────────────────────────────────

/**
 * The part of a Hermes reply meant for the ear: everything before the first fence (`memo/AGENTS.md`, the `iris` skill's call
 * reference). `more` says the reply holds fences, which the conversation shows.
 */
export function spokenPart(reply: string): { spoken: string; more: boolean } {
  const more = extractFences(reply).length > 0;
  const fenceAt = reply.search(/^ {0,3}(`{3,}|~{3,})/m);
  const spoken = (fenceAt === -1 ? reply : reply.slice(0, fenceAt)).replace(/\s+/g, " ").trim();
  return { spoken, more };
}

/** The result of a task as commentary the voice model says aloud: the spoken part, and that more is in the conversation. */
export function resultCommentary(reply: string, language: CallLanguage): string {
  const t = TEXT[language];
  const { spoken, more } = spokenPart(reply);
  const parts = [spoken === "" && !more ? t.done : spoken, more ? t.more : ""].filter(
    (p) => p !== "",
  );
  return clipCodePoints(parts.join(" "), COMMENTARY_MAX);
}

export const queuedCommentary = (language: CallLanguage) => TEXT[language].queued;
export const startedCommentary = (language: CallLanguage) => TEXT[language].started;
export const unclearCommentary = (language: CallLanguage) => TEXT[language].unclear;
export const failedCommentary = (language: CallLanguage) => TEXT[language].failed;

/** The one entry the call makes in the conversation (the memo's headline): running, or its length as `m:ss`. */
export function callHeadline(language: CallLanguage, seconds: number | null): string {
  if (seconds === null) return TEXT[language].headline(null);
  const whole = Math.max(0, Math.round(seconds));
  const time = `${Math.floor(whole / 60)}:${String(whole % 60).padStart(2, "0")}`;
  return TEXT[language].headline(time);
}

/** The title of a conversation a call began: it names no length, which the entry's headline gets at the end. */
export const callTitle = (language: CallLanguage): string => TEXT[language].title;

/** What the title is asked about: the start of a long call, where its subject is set. */
const TITLE_SOURCE_MAX = 6_000;

/** What the summarizer names an ended call from; null when the caller said nothing but fillers. */
export function titleSource(messages: readonly Exchange[], language: CallLanguage): string | null {
  const said = (m: Exchange) =>
    m.role === "owner" && m.content.trim() !== "" && !onlyFillers(m.content);
  if (!messages.some(said)) return null;
  const t = TEXT[language];
  const lines = messages.map(
    (m) => `${m.role === "owner" ? t.titleCaller : t.titleVoice}: ${m.content.trim()}`,
  );
  return clipCodePoints(`${t.titleAsk}\n\n${lines.join("\n")}`, TITLE_SOURCE_MAX);
}

/** A title on one line, at most `HEADLINE_MAX` characters, cut at a word with "…". */
export function clipTitle(title: string): string {
  const line = title.replace(/\s+/g, " ").trim();
  const chars = Array.from(line);
  if (chars.length <= HEADLINE_MAX) return line;
  const head = chars.slice(0, HEADLINE_MAX).join("");
  const space = head.lastIndexOf(" ");
  return `${(space > HEADLINE_MAX / 2 ? head.slice(0, space) : head.slice(0, -1)).trimEnd()}…`;
}

const TASK_CUT = "… ";

/** A task's text from the transcript: whitespace collapsed; past `TASK_MAX` characters, its last characters from a word start, marked with a leading "…" (the request usually stands at the end). */
export const taskText = (heard: string): string => {
  const whole = heard.replace(/\s+/g, " ").trim();
  const chars = Array.from(whole);
  if (chars.length <= TASK_MAX) return whole;
  const tail = chars.slice(-(TASK_MAX - TASK_CUT.length)).join("");
  const wordStart = tail.indexOf(" ");
  return TASK_CUT + (wordStart === -1 ? tail : tail.slice(wordStart + 1));
};
