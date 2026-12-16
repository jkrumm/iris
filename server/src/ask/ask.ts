import { MemoError } from "../memo/errors.js";
import { MAX_DOC_BYTES, MAX_SHOW_BYTES, ShowSpec } from "../memo/reply-artifacts.js";

// An Ask is a question an agent puts to the owner: its options, how a free text answer is taken, what happens unanswered. Iris knows
// the question and its answer, never who or what sent it (`from` is only a shown name).

export const ASK_STATES = ["open", "answered", "lapsed", "withdrawn"] as const;
export type AskState = (typeof ASK_STATES)[number];
export type ClosedAskState = Exclude<AskState, "open">;

/** `none`: options only; `optional`: an option, a text or both; `required`: the answer carries a text. */
export const ASK_TEXT_MODES = ["none", "optional", "required"] as const;
export type AskTextMode = (typeof ASK_TEXT_MODES)[number];

export const OUTCOME_TONES = ["neutral", "info", "success", "warning", "danger"] as const;
export type OutcomeTone = (typeof OUTCOME_TONES)[number];

/**
 * Where an ask came from. `api`: a sender put it with `POST /asks`. `reply`: a Hermes reply held an `iris-ask` fence, so the ask belongs
 * to that memo and its conversation and its answer is the next turn of the thread (`memo/reply-asks.ts`).
 */
export const ASK_ORIGINS = ["api", "reply"] as const;
export type AskOrigin = (typeof ASK_ORIGINS)[number];

export const MAX_ASK_OPTIONS = 5;
export const MAX_ANSWER_TEXT = 2000;
/** A closed ask is deleted this long after it closed. */
export const ASK_RETENTION_MS = 30 * 24 * 60 * 60 * 1000;

export interface AskOption {
  id: string;
  label: string;
  detail: string | null;
  recommended: boolean;
  destructive: boolean;
}

export interface DocAttachment {
  format: "markdown" | "html";
  title: string;
  content: string;
}

/** One `iris-show` spec (an object with `type`), or a document. */
export type AskAttachment = Record<string, unknown> | DocAttachment;

/** A document has a `format`; no show spec does. */
export const isDocAttachment = (attachment: AskAttachment): attachment is DocAttachment =>
  "format" in attachment;

/** The question as stored: the request normalised (times as UTC ISO, `text` defaulted, absent fields null). Never changes. */
export interface AskRequest {
  from: string;
  question: string;
  context: string | null;
  attachment: AskAttachment | null;
  options: AskOption[];
  text: AskTextMode;
  fallback: { option: string; at: string } | null;
  expiresAt: string | null;
  url: string | null;
}

export interface AskAnswer {
  option: string | null;
  text: string | null;
  /** The device that answered (its name from the token map). */
  device: string;
  at: string;
}

export interface AskOutcome {
  text: string;
  tone: OutcomeTone;
  at: string;
}

/** The memo and conversation an ask of origin `reply` belongs to. */
export interface AskLink {
  memoId: string;
  threadId: string;
}

export interface Ask {
  id: string;
  origin: AskOrigin;
  /** Set exactly when `origin` is `reply`. */
  link: AskLink | null;
  /** The device name of the token that created it; with `key` the idempotency key. */
  caller: string;
  key: string;
  request: AskRequest;
  /** The earlier of `fallback.at` and `expiresAt`: when an open ask lapses. */
  dueAt: string | null;
  state: AskState;
  createdAt: string;
  closedAt: string | null;
  answer: AskAnswer | null;
  outcome: AskOutcome | null;
}

/** The body of `POST /asks` without `key`, as the schema let it through. */
export interface AskInput {
  from: string;
  question: string;
  context?: string | undefined;
  attachment?: AskAttachment | undefined;
  options?:
    | Array<{
        id: string;
        label: string;
        detail?: string | undefined;
        recommended?: boolean | undefined;
        destructive?: boolean | undefined;
      }>
    | undefined;
  text?: AskTextMode | undefined;
  fallback?: { option: string; at: string } | undefined;
  expiresAt?: string | undefined;
  url?: string | undefined;
}

const refuse = (message: string): never => {
  throw new MemoError("bad_request", message);
};

const encoder = new TextEncoder();

function instant(value: string, field: string): string {
  const ms = Date.parse(value);
  if (Number.isNaN(ms))
    refuse(
      `${field} is not a time: send an ISO 8601 instant with a zone, like 2026-12-16T18:00:00+01:00`,
    );
  return new Date(ms).toISOString();
}

function attachmentOf(attachment: AskAttachment): AskAttachment {
  if ("format" in attachment) {
    const doc = attachment as DocAttachment;
    if (encoder.encode(doc.content).byteLength > MAX_DOC_BYTES) {
      refuse(`attachment.content is over ${MAX_DOC_BYTES / 1024} KiB: shorten the document`);
    }
    if (doc.content.trim() === "") refuse("attachment.content is empty: send the document text");
    return { format: doc.format, title: doc.title, content: doc.content };
  }
  if (encoder.encode(JSON.stringify(attachment)).byteLength > MAX_SHOW_BYTES) {
    refuse(`attachment is over ${MAX_SHOW_BYTES / 1024} KiB: send a smaller spec`);
  }
  const parsed = ShowSpec.safeParse(attachment);
  if (!parsed.success) {
    const issue = parsed.error.issues[0];
    const path = ["attachment", ...(issue?.path ?? [])].join(".");
    refuse(
      `${path}: ${issue?.message ?? "invalid"}: send an iris-show spec (contracts/schema/artifacts.show-spec.json)`,
    );
  }
  return attachment;
}

function optionsOf(input: AskInput, text: AskTextMode): AskOption[] {
  const options = (input.options ?? []).map((o) => ({
    id: o.id,
    label: o.label,
    detail: o.detail ?? null,
    recommended: o.recommended ?? false,
    destructive: o.destructive ?? false,
  }));
  if (options.length === 1) {
    refuse(
      'one option is no choice: give 2 to 5 options, or none with text "required" for a free answer',
    );
  }
  if (options.length === 0 && text !== "required") {
    refuse(
      'an ask without options needs a free answer: give 2 to 5 options, or set text to "required"',
    );
  }
  const seenIds = new Set<string>();
  const seenLabels = new Set<string>();
  for (const option of options) {
    if (seenIds.has(option.id))
      refuse(`option id "${option.id}" is used twice: give each option its own id`);
    seenIds.add(option.id);
    const label = option.label.trim().toLowerCase();
    if (seenLabels.has(label))
      refuse(`option label "${option.label}" is used twice: give each option its own label`);
    seenLabels.add(label);
  }
  const recommended = options.filter((o) => o.recommended).map((o) => `"${o.id}"`);
  if (recommended.length > 1) {
    refuse(
      `options ${recommended.join(" and ")} are all recommended: mark at most one option recommended`,
    );
  }
  return options;
}

/**
 * The stored form of a create body, or a 400 whose message says how to fix it. Times are not compared with the clock here, so a
 * replay of an ask whose time has passed still finds its original (`assertFuture` runs for a new ask only).
 */
export function normalizeAsk(input: AskInput): AskRequest {
  if (!input.question.trim().endsWith("?")) {
    refuse(
      'question must end with "?": put it as a question, for example "Deploy the build to production?"',
    );
  }
  const text = input.text ?? "optional";
  const options = optionsOf(input, text);
  let fallback: AskRequest["fallback"] = null;
  if (input.fallback) {
    const named = options.find((o) => o.id === input.fallback?.option);
    const ids = options.map((o) => `"${o.id}"`).join(", ");
    if (!named) {
      refuse(
        options.length === 0
          ? "fallback needs an option to name: drop the fallback or give options"
          : `fallback.option "${input.fallback.option}" names no option: use one of ${ids}`,
      );
    }
    if (named?.destructive) {
      refuse(
        `fallback.option "${named.id}" is destructive: a fallback is applied unanswered, so name a safe option`,
      );
    }
    fallback = { option: input.fallback.option, at: instant(input.fallback.at, "fallback.at") };
  }
  if (input.url !== undefined) {
    let protocol = "";
    try {
      protocol = new URL(input.url).protocol;
    } catch {
      refuse("url is not a URL: send an absolute https or http URL");
    }
    if (protocol !== "https:" && protocol !== "http:") refuse("url must be https or http");
  }
  return {
    from: input.from,
    question: input.question,
    context: input.context ?? null,
    attachment: input.attachment === undefined ? null : attachmentOf(input.attachment),
    options,
    text,
    fallback,
    expiresAt: input.expiresAt === undefined ? null : instant(input.expiresAt, "expiresAt"),
    url: input.url ?? null,
  };
}

/** A new ask's times must lie ahead. */
export function assertFuture(request: AskRequest, now: Date): void {
  const at = now.toISOString();
  if (request.fallback && request.fallback.at <= at) {
    refuse(`fallback.at ${request.fallback.at} is in the past: give a time after ${at}`);
  }
  if (request.expiresAt !== null && request.expiresAt <= at) {
    refuse(`expiresAt ${request.expiresAt} is in the past: give a time after ${at}`);
  }
}

export function dueAtOf(request: AskRequest): string | null {
  const times = [request.fallback?.at, request.expiresAt ?? undefined].filter(
    (t): t is string => t !== undefined,
  );
  return times.length === 0 ? null : (times.toSorted()[0] as string);
}

/** JSON with sorted keys at every depth: the same body in another key order is the same ask. */
export function canonicalJson(value: unknown): string {
  const sort = (node: unknown): unknown => {
    if (Array.isArray(node)) return node.map(sort);
    if (typeof node !== "object" || node === null) return node;
    return Object.fromEntries(
      Object.keys(node)
        .toSorted()
        .map((key) => [key, sort((node as Record<string, unknown>)[key])]),
    );
  };
  return JSON.stringify(sort(value));
}

/** An answer checked against the ask's options and text mode; a blank text counts as none. */
export function normalizeAnswer(
  request: AskRequest,
  input: { option?: string | undefined; text?: string | undefined },
): { option: string | null; text: string | null } {
  const option = input.option ?? null;
  const text = input.text?.trim() || null;
  if (option !== null && !request.options.some((o) => o.id === option)) {
    refuse(
      request.options.length === 0
        ? "this ask has no options: answer with text"
        : `option "${option}" is not an option of this ask: use one of ${request.options.map((o) => `"${o.id}"`).join(", ")}`,
    );
  }
  if (text !== null && request.text === "none")
    refuse("this ask takes no text: answer with an option");
  if (text === null && request.text === "required")
    refuse("this ask needs a text answer: send text");
  if (option === null && text === null) refuse("an answer needs an option or a text");
  return { option, text };
}
