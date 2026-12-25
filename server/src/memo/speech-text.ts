/**
 * The speech-ready variant of an answer (TDD §3, speech): what `GET /v1/memos/:id/speech` and every spoken
 * reply synthesize instead of the stored markdown. Pure and derived on demand, never stored: the speech
 * cache is keyed on the variant text, so a changed reply re-synthesizes and an unchanged one hits.
 */
import { type ArtifactKind, readArtifact } from "./reply-artifacts.js";
import { readAskFence, REPLY_ASK_LANG } from "./reply-asks.js";

/** Cleaned replies up to this many characters (about 40 s aloud) are spoken whole; longer ones fall back to the summary. */
export const SPEECH_MAX_CHARS = 600;

/** What `GET /memos/:id/speech?variant=` can ask for; absent is `speechVariant`'s own choice. */
export const SPEECH_VARIANTS = ["summary", "full"] as const;
export type SpeechVariant = (typeof SPEECH_VARIANTS)[number];

/**
 * The most a `full` read speaks (about 13 minutes aloud, three synthesis chunks): it bounds the spend and the wait of one
 * request. A longer reply is cut at a sentence; 74 of 84 production replies are under 600 characters, none near this.
 */
export const SPEECH_FULL_MAX_CHARS = 12_000;

/** One door call takes at most this much text: the door answers 400 over 4096 characters, so a long read goes in pieces below it. */
export const SPEECH_CHUNK_CHARS = 3_500;

type Language = "de" | "en";

interface Phrases {
  code: string;
  diagram: string;
  /** An `iris-show` / `iris-doc` artifact: its title is spoken, a generic phrase without one. */
  show: (title: string | null) => string;
  doc: (title: string | null) => string;
  table: (rows: number) => string;
  /** An `iris-ask` fence: the question, then the labels of its options; just the question for a free answer. */
  ask: (question: string, labels: string[]) => string;
  details: string;
}

/** `A, B or C`: the labels of an ask's options, read as a choice. */
const joinLabels = (labels: string[], or: string) =>
  labels.length < 2
    ? labels.join("")
    : `${labels.slice(0, -1).join(", ")} ${or} ${labels.at(-1) ?? ""}`;

const PHRASES: Record<Language, Phrases> = {
  de: {
    code: "ein Codeblock",
    diagram: "ein Diagramm",
    show: (title) => (title ? `eine Darstellung: ${title}` : "eine Darstellung"),
    doc: (title) => (title ? `ein Dokument: ${title}` : "ein Dokument"),
    table: (rows: number) => `eine Tabelle mit ${rows} ${rows === 1 ? "Zeile" : "Zeilen"}`,
    ask: (question, labels) =>
      labels.length === 0 ? question : `${question} Zur Wahl: ${joinLabels(labels, "oder")}.`,
    details: "Details auf dem Bildschirm.",
  },
  en: {
    code: "a code block",
    diagram: "a diagram",
    show: (title) => (title ? `a visual: ${title}` : "a visual"),
    doc: (title) => (title ? `a document: ${title}` : "a document"),
    table: (rows: number) => `a table with ${rows} ${rows === 1 ? "row" : "rows"}`,
    ask: (question, labels) =>
      labels.length === 0 ? question : `${question} Choose from: ${joinLabels(labels, "or")}.`,
    details: "Details on screen.",
  },
};

/** Blocks replaced by nothing: language detection reads the prose only. */
const NO_PHRASES: Phrases = {
  code: "",
  diagram: "",
  show: () => "",
  doc: () => "",
  table: () => "",
  ask: () => "",
  details: "",
};

// Frequent function words that separate the two languages; code and URLs are stripped before counting.
const GERMAN_WORDS = new Set([
  "der",
  "die",
  "das",
  "und",
  "ist",
  "nicht",
  "ein",
  "eine",
  "mit",
  "für",
  "auf",
  "den",
  "dem",
  "zu",
  "von",
  "es",
  "ich",
  "sie",
  "wir",
  "auch",
  "sich",
  "wird",
  "wurde",
  "aber",
  "oder",
  "dass",
  "im",
  "als",
  "bei",
  "noch",
  "nur",
  "kann",
  "habe",
  "hat",
  "sind",
  "war",
  "wenn",
  "dann",
]);
const ENGLISH_WORDS = new Set([
  "the",
  "and",
  "is",
  "not",
  "a",
  "an",
  "with",
  "for",
  "on",
  "of",
  "to",
  "in",
  "it",
  "i",
  "you",
  "we",
  "also",
  "was",
  "were",
  "but",
  "or",
  "that",
  "as",
  "at",
  "only",
  "can",
  "have",
  "has",
  "are",
  "this",
  "then",
  "if",
  "will",
  "be",
]);

/** German unless English words clearly win: the transcripts are mostly German, so a tie or no signal is German. */
export function detectLanguage(markdown: string): Language {
  const prose = summarizeBlocks(markdown.replace(/\r\n?/g, "\n").split("\n"), NO_PHRASES)
    .join("\n")
    .replace(/`[^`]*`/g, " ")
    .replace(/\b(?:https?:\/\/|www\.)\S+/gi, " ");
  let de = 0;
  let en = 0;
  for (const word of prose.toLowerCase().match(/[\p{L}]+/gu) ?? []) {
    if (GERMAN_WORDS.has(word)) de++;
    if (ENGLISH_WORDS.has(word)) en++;
  }
  return en > de ? "en" : "de";
}

const DIAGRAM_LANGS = new Set(["mermaid", "plantuml", "puml", "dot", "graphviz", "d2", "ditaa"]);
// Any indentation: a fence under a list item sits four or more spaces in, and is still a fence.
const FENCE_OPEN = /^\s*(`{3,}|~{3,})(.*)$/;
// A separator row always has a pipe, so a one-column table (`| --- |`) counts and a bare `---` rule does not.
const TABLE_SEPARATOR = /^(?=.*\|)\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/;
const SENTENCE_END = /[.!?:;…]["')\]]?$/;

/** The opening fence of a block: CommonMark forbids a backtick in a backtick fence's info string (` ```foo``` ` is inline code). */
function openingFence(line: string): { marker: string; lang: string; info: string } | null {
  const match = FENCE_OPEN.exec(line);
  if (!match) return null;
  const marker = match[1] ?? "";
  const info = (match[2] ?? "").trim();
  if (marker.startsWith("`") && info.includes("`")) return null;
  const lang = info.split(/\s+/)[0] ?? "";
  return { marker, lang: lang.toLowerCase(), info: info.slice(lang.length).trim() };
}

/**
 * An artifact fence as the reply shows it: undefined when it is invalid (it stays a code block, so speech says one),
 * else its title (null without one), with the same validation the asset pass applies.
 */
function artifactTitle(params: {
  kind: ArtifactKind;
  info: string;
  body: string;
}): string | null | undefined {
  const artifact = readArtifact({ kind: params.kind, info: params.info, source: params.body });
  if (!artifact) return undefined;
  return artifact.title?.replace(/\s+/g, " ").trim() || null;
}

/** Fences and tables become one-line summaries; everything else passes through for the inline pass. */
function summarizeBlocks(lines: string[], phrases: Phrases): string[] {
  const out: string[] = [];
  // Only the first `iris-ask` fence is an ask; a later one stays a code block.
  let askFences = 0;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i] ?? "";

    const fence = openingFence(line);
    if (fence) {
      const { marker } = fence;
      const closing = new RegExp(`^\\s*${marker[0]}{${marker.length},}\\s*$`);
      let end = i + 1;
      while (end < lines.length && !closing.test(lines[end] ?? "")) end++;
      let phrase = DIAGRAM_LANGS.has(fence.lang) ? phrases.diagram : phrases.code;
      if (fence.lang === "iris-show" || fence.lang === "iris-doc") {
        const body = lines.slice(i + 1, end).join("\n");
        const kind = fence.lang === "iris-show" ? "show" : "doc";
        const title = artifactTitle({ kind, info: fence.info, body });
        if (title !== undefined)
          phrase = kind === "show" ? phrases.show(title) : phrases.doc(title);
      }
      if (fence.lang === REPLY_ASK_LANG && askFences++ === 0) {
        const outcome = readAskFence({
          info: fence.info,
          source: lines.slice(i + 1, end).join("\n"),
        });
        if (outcome.ok) {
          phrase = phrases.ask(
            outcome.input.question.replace(/\s+/g, " ").trim(),
            (outcome.input.options ?? []).map((o) => o.label.replace(/\s+/g, " ").trim()),
          );
        }
      }
      out.push("", phrase, "");
      i = end; // an unclosed fence runs to the end of the reply
      continue;
    }

    const next = lines[i + 1];
    if (line.includes("|") && next !== undefined && TABLE_SEPARATOR.test(next)) {
      let end = i + 2;
      while (
        end < lines.length &&
        (lines[end] ?? "").includes("|") &&
        (lines[end] ?? "").trim() !== ""
      ) {
        end++;
      }
      out.push("", phrases.table(end - (i + 2)), "");
      i = end - 1;
      continue;
    }

    out.push(line);
  }
  return out;
}

/** Markup that survives on a single line, removed. Inline code is parked first so its contents stay literal. */
function stripInline(line: string): string {
  const literal: string[] = [];
  const park = (value: string) => `\uE000${literal.push(value) - 1}\uE000`;
  // One pass from left to right: an escape outside a code span parks its character, inside one it stays literal.
  let text = line.replace(
    /\\([\\`*_{}[\]()#+\-.!|~>])|(`+)(.+?)\2/g,
    (_, char: string | undefined, __, body: string) => park(char ?? body.trim()),
  );
  text = text
    .replace(/<\/?[a-zA-Z][^>\n]*>/g, "") // inline html and <https://autolinks>
    .replace(/!\[([^\]]*)\]\([^)]*\)/g, "$1") // images keep their alt text
    .replace(/\[([^\]]+)\]\([^)]*\)/g, "$1") // links keep their text, drop the url
    .replace(/\[([^\]]+)\]\[[^\]]*\]/g, "$1")
    .replace(/\b(?:https?:\/\/|www\.)[^\s<>)\]]*[^\s<>)\].,;:!?'"]/gi, "")
    .replace(/\*\*(?=\S)(.+?)(?<=\S)\*\*/g, "$1")
    .replace(/(?<![\w_])__(?=\S)(.+?)(?<=\S)__(?![\w_])/g, "$1")
    .replace(/\*(?=[^\s*])(.+?)(?<=[^\s*])\*/g, "$1")
    .replace(/(?<![\w_])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![\w_])/g, "$1")
    .replace(/~~(?=\S)(.+?)(?<=\S)~~/g, "$1");
  return text.replace(/\uE000(\d+)\uE000/g, (_, index: string) => literal[Number(index)] ?? "");
}

/** One line of block-level markdown to plain text, or null when the line carries no words (a rule, a setext underline). */
function stripLine(raw: string): string | null {
  const line = raw.trim();
  if (line === "") return "";
  if (/^([-*_])(\s*\1){2,}$/.test(line) || /^=+$/.test(line)) return null;

  const heading = /^#{1,6}\s+(.*?)(\s+#+)?$/.exec(line);
  const item = /^(?:[-*+]|\d+[.)])\s+(?:\[[ xX]\]\s+)?(.*)$/.exec(line);
  const quote = /^>+\s?(.*)$/.exec(line);
  const body = heading?.[1] ?? item?.[1] ?? quote?.[1] ?? line;

  const text = stripInline(body).replace(/\s+/g, " ").trim();
  if (text === "") return null;
  // Headings and list items have no full stop of their own; without one the voice runs them together.
  return (heading || item) && !SENTENCE_END.test(text) ? `${text}.` : text;
}

/** Markdown to text a voice can read: no syntax, no code, no table cells, no URLs. */
export function markdownToSpeech(
  markdown: string,
  language: Language = detectLanguage(markdown),
): string {
  const lines = markdown.replace(/\r\n?/g, "\n").split("\n");
  const stripped = summarizeBlocks(lines, PHRASES[language])
    // Reference definitions (`[1]: https://…`) are all url.
    .filter((line) => !/^\s{0,3}\[[^\]]+\]:\s+\S+/.test(line))
    .map(stripLine);

  const paragraphs: string[] = [];
  let current: string[] = [];
  const flush = () => {
    if (current.length > 0) paragraphs.push(current.join(" "));
    current = [];
  };
  for (const line of stripped) {
    if (line === "") flush();
    else if (line !== null) current.push(line);
  }
  flush();

  return (
    paragraphs
      .join("\n\n")
      // Where a url or link was dropped. Only a mark that ends a word: the dot of `.env` or `./setup` starts one.
      .replace(/\s+(?=[.,;:!?]+(?:$|[\s"'“”»)\]]))/g, "")
      .replace(/([.!?])(?:\s*[.,;](?=$|[\s.,;:!?"'“”»)\]]))+/g, "$1")
      .replace(/[ \t]{2,}/g, " ")
      .trim()
  );
}

/** The longest run of whole sentences that fits `max`, else a hard cut at a word. */
function clip(text: string, max: number): string {
  if (text.length <= max) return text;
  // A terminator counts as a sentence end when whitespace follows it, including at the very end of the cut.
  const ends = [...text.slice(0, max + 1).matchAll(/[.!?](?=\s)/g)].map((m) => m.index ?? 0);
  const sentence = ends.at(-1) ?? -1;
  if (sentence >= max / 2 && sentence < max) return text.slice(0, sentence + 1);
  const head = text.slice(0, max);
  const word = head.lastIndexOf(" ");
  return `${(word > 0 ? head.slice(0, word) : head).replace(/[,;:\s]+$/, "")}.`;
}

/**
 * What to speak for a memo. A reply is spoken as cleaned text when it fits `SPEECH_MAX_CHARS`; a longer one
 * speaks the triage `spoken` summary plus "details on screen" (the first sentences of the reply when the
 * summary is missing). Without a reply the summary is all there is. The summary phrases follow the reply's
 * language, since a German transcript usually gets a German answer.
 */
export function speechVariant(params: { reply: string | null; spoken: string | null }): string {
  const reply = params.reply?.trim() ?? "";
  if (reply === "") {
    const alone = params.spoken ? markdownToSpeech(params.spoken) : "";
    return clip(alone, SPEECH_MAX_CHARS);
  }

  // The reply decides the language of everything spoken, the summary included.
  const language = detectLanguage(reply);
  const spoken = params.spoken ? markdownToSpeech(params.spoken, language) : "";
  const cleaned = markdownToSpeech(reply, language);
  if (cleaned.length <= SPEECH_MAX_CHARS) return cleaned || clip(spoken, SPEECH_MAX_CHARS);

  // The summary is capped too (the agw schema allows 300 characters, a stored one may be anything).
  const room = SPEECH_MAX_CHARS - PHRASES[language].details.length - 1;
  return `${clip(spoken || cleaned, room)} ${PHRASES[language].details}`;
}

/**
 * Whether a reply is spoken whole (`speechVariant` does not need triage's `spoken` line for it): a reply whose cleaned
 * text is not empty and fits `SPEECH_MAX_CHARS`.
 */
export function isSpokenWhole(reply: string | null): boolean {
  const text = reply?.trim() ?? "";
  if (text === "") return false;
  // Nothing left of the reply once cleaned (a bare URL): `speechVariant` falls back to triage's line.
  const cleaned = markdownToSpeech(text, detectLanguage(text));
  return cleaned !== "" && cleaned.length <= SPEECH_MAX_CHARS;
}

/**
 * `variant=summary`: the triage `spoken` line alone, with no "details on screen" suffix; the first sentences of the reply
 * when the memo has none. Never longer than `SPEECH_MAX_CHARS`.
 */
function summarySpeech(params: { reply: string | null; spoken: string | null }): string {
  const reply = params.reply?.trim() ?? "";
  const language = reply === "" ? undefined : detectLanguage(reply);
  const spoken = params.spoken ? markdownToSpeech(params.spoken, language) : "";
  return clip(spoken || (reply === "" ? "" : markdownToSpeech(reply, language)), SPEECH_MAX_CHARS);
}

/** `variant=full`: the whole cleaned reply up to `SPEECH_FULL_MAX_CHARS`, cut at a sentence beyond it. Without a reply, the `spoken` line. */
function fullSpeech(params: { reply: string | null; spoken: string | null }): string {
  const reply = params.reply?.trim() ?? "";
  const language = reply === "" ? undefined : detectLanguage(reply);
  const cleaned = reply === "" ? "" : markdownToSpeech(reply, language);
  const spoken = params.spoken ? markdownToSpeech(params.spoken, language) : "";
  return clip(cleaned || spoken, SPEECH_FULL_MAX_CHARS);
}

/** The text a request speaks: the named variant, or `speechVariant` when none is named. */
export function speechText(
  params: { reply: string | null; spoken: string | null },
  variant: SpeechVariant | undefined,
): string {
  if (variant === "summary") return summarySpeech(params);
  if (variant === "full") return fullSpeech(params);
  return speechVariant(params);
}

/**
 * Splits `text` into pieces of at most `max` characters for one synthesis call each: at paragraph breaks first, then at
 * sentence ends, then at a word. Joining the pieces with a space gives back the text (up to the whitespace at the cuts).
 */
export function splitForSpeech(text: string, max: number = SPEECH_CHUNK_CHARS): string[] {
  const pieces: string[] = [];
  for (const paragraph of text.split(/\n{2,}/)) {
    let rest = paragraph.trim();
    while (rest.length > max) {
      // The last sentence end in the first `max` characters, else the last space, else a hard cut.
      const window = rest.slice(0, max + 1);
      const sentence = Math.max(
        ...[...window.matchAll(/[.!?](?=\s)/g)].map((m) => (m.index ?? 0) + 1),
        0,
      );
      const space = window.lastIndexOf(" ");
      const cut = sentence >= max / 2 ? sentence : space > 0 ? space : max;
      pieces.push(rest.slice(0, cut).trim());
      rest = rest.slice(cut).trim();
    }
    if (rest !== "") pieces.push(rest);
  }
  const chunks: string[] = [];
  for (const piece of pieces) {
    const last = chunks.at(-1);
    if (last !== undefined && last.length + piece.length + 2 <= max) {
      chunks[chunks.length - 1] = `${last}\n\n${piece}`;
    } else chunks.push(piece);
  }
  return chunks;
}
