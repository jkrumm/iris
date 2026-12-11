import {
  context,
  SpanKind,
  SpanStatusCode,
  startRootSpan,
  trace,
  withSpan as startChildSpan,
} from "basalt-server/telemetry";
import type { Span as OtelSpan } from "basalt-server/telemetry";

// The server's span helpers over the API `basalt-server/telemetry` registers; the entry file starts the exporters.
// Without an endpoint (local dev) every call is a no-op. The trace id of a memo is derived from its id
// (`traceIdFromMemoId`), so its trace joins its row and the client records with no correlation column.

export const SCOPE = "iris-server";

type AttrValue = string | number | boolean;
export type SpanAttributes = Record<string, AttrValue | null | undefined>;

export interface Span {
  setAttributes(attrs: SpanAttributes): void;
}

const KINDS = { internal: SpanKind.INTERNAL, server: SpanKind.SERVER, client: SpanKind.CLIENT };
type Kind = keyof typeof KINDS;

const tracer = () => trace.getTracer(SCOPE);

/** Drops `null` and `undefined`: an absent fact is an absent attribute. */
function present(attrs: SpanAttributes | undefined): Record<string, AttrValue> {
  const out: Record<string, AttrValue> = {};
  for (const [key, value] of Object.entries(attrs ?? {})) {
    if (value !== null && value !== undefined) out[key] = value;
  }
  return out;
}

const facade = (span: OtelSpan | undefined): Span => ({
  setAttributes(attrs) {
    span?.setAttributes(present(attrs));
  },
});

/** The currently active span (`withSpan`/`withRootSpan`), or one that drops what it is given. */
export function getActiveSpan(): Span {
  return facade(trace.getActiveSpan());
}

/**
 * Runs `fn` inside a child of the active span (basalt-server's `withSpan`): a throw records the exception, marks the
 * span errored without a status message and re-throws.
 */
export function withSpan<T>(
  name: string,
  attrs: SpanAttributes,
  fn: (span: Span) => Promise<T>,
  kind: Kind = "internal",
): Promise<T> {
  return startChildSpan(name, { kind: KINDS[kind], attributes: present(attrs) }, (span) =>
    fn(facade(span)),
  );
}

/**
 * Runs `fn` inside a new root span on the given trace id (a memo's, see `traceIdFromMemoId`). basalt-server's
 * `withSpan` only starts children, so the root keeps its own wrapper.
 */
export function withRootSpan<T>(
  params: { traceId: string; name: string; attrs?: SpanAttributes; kind?: Kind },
  fn: (span: Span) => Promise<T>,
): Promise<T> {
  const span = startRootSpan(tracer(), params.name, {
    traceId: params.traceId,
    kind: KINDS[params.kind ?? "server"],
    attributes: present(params.attrs),
  });
  return context.with(trace.setSpan(context.active(), span), async () => {
    try {
      const result = await fn(facade(span));
      span.setStatus({ code: SpanStatusCode.OK });
      return result;
    } catch (err) {
      span.setStatus({
        code: SpanStatusCode.ERROR,
        message: err instanceof Error ? err.message : String(err),
      });
      span.recordException(err instanceof Error ? err : String(err));
      throw err;
    } finally {
      span.end();
    }
  });
}

/** When a span that has already ended started and ended, in epoch milliseconds. */
export function spanWindow(durationMs: number, now: number = Date.now()) {
  return { startTime: now - Math.max(0, durationMs), endTime: now };
}

/**
 * Records a span that has already ended: its duration is known, nothing runs inside it (an HTTP request, a long-lived
 * stream's close). It is a root span of its own trace unless called inside `withSpan`; `error` marks it errored.
 */
export function recordSpan(params: {
  name: string;
  kind?: Kind;
  durationMs: number;
  attrs?: SpanAttributes;
  error?: string;
}): void {
  const { startTime, endTime } = spanWindow(params.durationMs);
  const span = tracer().startSpan(params.name, {
    kind: KINDS[params.kind ?? "internal"],
    attributes: present(params.attrs),
    startTime,
  });
  span.setStatus(
    params.error === undefined
      ? { code: SpanStatusCode.OK }
      : { code: SpanStatusCode.ERROR, message: params.error },
  );
  span.end(endTime);
}

/**
 * The 32-hex trace id of a memo UUID (dashes stripped). An id that is not UUID-shaped gets a random trace id.
 */
export function traceIdFromMemoId(memoId: string): string {
  const hex = memoId.replace(/-/g, "").toLowerCase();
  if (/^(?!0{32})[0-9a-f]{32}$/.test(hex)) return hex;
  return Array.from(crypto.getRandomValues(new Uint8Array(16)), (b) =>
    b.toString(16).padStart(2, "0"),
  ).join("");
}
