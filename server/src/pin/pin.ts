import { z } from "zod";
import { MemoError } from "../memo/errors.js";
import { MAX_DOC_BYTES, MAX_SHOW_BYTES, ShowSpec, TONES } from "../memo/reply-artifacts.js";

// A Pin is a card any script keeps current under a name: one `iris-show` spec or a document, replaced by the next PUT. Iris holds
// the latest view only (no history) and never knows what sent it (`from` is a shown name).

export const PIN_TONES = TONES;
export type PinTone = (typeof PIN_TONES)[number];

/** A new key past this many pins is refused. */
export const MAX_PINS = 20;
/** `staleAfter` in seconds: a minute to thirty days. */
export const MIN_STALE_AFTER = 60;
export const MAX_STALE_AFTER = 30 * 24 * 60 * 60;

export interface PinDoc {
  format: "markdown" | "html";
  content: string;
}

/** One `iris-show` spec (an object with `type`), or a document. */
export type PinContent = Record<string, unknown> | PinDoc;

/** A document has a `format`; no show spec does. */
export const isDoc = (content: PinContent): content is PinDoc => "format" in content;

/** What `content` holds: a spec, or the format of the document. */
export const kindOf = (content: PinContent): "show" | "markdown" | "html" =>
  isDoc(content) ? content.format : "show";

/** The card as stored: the body normalised (absent fields null). */
export interface PinRequest {
  title: string;
  from: string;
  summary: string | null;
  tone: PinTone | null;
  content: PinContent;
  staleAfter: number | null;
}

export interface Pin {
  key: string;
  request: PinRequest;
  createdAt: string;
  /** When the stored request last changed. */
  updatedAt: string;
  /** When a producer last sent the card, changed or not: what `staleAfter` counts from. */
  checkedAt: string;
}

/** A pin as read: `stale` is computed from the clock and `checkedAt` at the moment of the read. */
export interface PinView extends Pin {
  stale: boolean;
}

/** The body of `PUT /pins/:key` as the schema let it through. */
export interface PinInput {
  title: string;
  from: string;
  summary?: string | undefined;
  tone?: PinTone | undefined;
  content: PinContent;
  staleAfter?: number | undefined;
}

const refuse = (message: string): never => {
  throw new MemoError("bad_request", message);
};

const encoder = new TextEncoder();

const DocContent = z.strictObject({
  format: z.enum(["markdown", "html"]),
  content: z.string(),
});

function contentOf(content: PinContent): PinContent {
  if (isDoc(content)) {
    const parsed = DocContent.safeParse(content);
    if (!parsed.success) {
      const issue = parsed.error.issues[0];
      const path = ["content", ...(issue?.path ?? [])].join(".");
      refuse(
        `${path}: ${issue?.message ?? "invalid"}: send {format: "markdown" | "html", content}`,
      );
    }
    const doc = content;
    if (encoder.encode(doc.content).byteLength > MAX_DOC_BYTES) {
      refuse(`content.content is over ${MAX_DOC_BYTES / 1024} KiB: shorten the document`);
    }
    if (doc.content.trim() === "") refuse("content.content is empty: send the document text");
    return { format: doc.format, content: doc.content };
  }
  if (encoder.encode(JSON.stringify(content)).byteLength > MAX_SHOW_BYTES) {
    refuse(`content is over ${MAX_SHOW_BYTES / 1024} KiB: send a smaller spec`);
  }
  const parsed = ShowSpec.safeParse(content);
  if (!parsed.success) {
    const issue = parsed.error.issues[0];
    const path = ["content", ...(issue?.path ?? [])].join(".");
    refuse(
      `${path}: ${issue?.message ?? "invalid"}: send an iris-show spec (contracts/schema/artifacts.show-spec.json) or {format, content}`,
    );
  }
  return content;
}

/** The stored form of a put body, or a 400 whose message says how to fix it. */
export function normalizePin(input: PinInput): PinRequest {
  return {
    title: input.title,
    from: input.from,
    summary: input.summary ?? null,
    tone: input.tone ?? null,
    content: contentOf(input.content),
    staleAfter: input.staleAfter ?? null,
  };
}

/** The bytes a pin's content takes on the wire, for the log line. */
export const contentBytes = (content: PinContent): number =>
  encoder.encode(isDoc(content) ? content.content : JSON.stringify(content)).byteLength;

export const isStale = (pin: Pin, now: Date): boolean =>
  pin.request.staleAfter !== null &&
  now.getTime() - Date.parse(pin.checkedAt) > pin.request.staleAfter * 1000;
