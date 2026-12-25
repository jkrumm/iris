import { MemoError } from "../memo/errors.js";
import { log as defaultLog } from "./log.js";
import { deploymentEnvironmentName, type LogSeverity } from "./log-format.js";

// The client telemetry relay (TDD §8): a batch of spans and logs from the iOS or macOS app, re-emitted
// as OTLP JSON with the client's own resource (`service.name=iris-ios|iris-macos`). The memo trace id
// is kept as sent, so a phone span lands in the same trace as the server's `memo` span. The batch shape
// is `TelemetryBatch` in `http/schemas.ts`; the types here mirror it (the route passes the validated body).

type Attributes = Record<string, string | number | boolean>;

type StatusCode = "unset" | "ok" | "error";
// The OTLP proto enums.
const STATUS_CODE: Record<StatusCode, number> = { unset: 0, ok: 1, error: 2 };
const SEVERITY_NUMBER: Record<LogSeverity, number> = { info: 9, warn: 13, error: 17 };
const SEVERITY_TEXT: Record<LogSeverity, string> = { info: "INFO", warn: "WARN", error: "ERROR" };

type OtlpValue =
  | { stringValue: string }
  | { intValue: string }
  | { doubleValue: number }
  | { boolValue: boolean };

function toOtlpValue(v: string | number | boolean): OtlpValue {
  if (typeof v === "boolean") return { boolValue: v };
  if (typeof v === "number") {
    return Number.isInteger(v) ? { intValue: String(v) } : { doubleValue: v };
  }
  return { stringValue: v };
}

const toOtlpAttributes = (attrs: Attributes) =>
  Object.entries(attrs).map(([key, value]) => ({ key, value: toOtlpValue(value) }));

export interface RelaySpan {
  traceId: string;
  spanId: string;
  parentSpanId?: string;
  name: string;
  startTime: string;
  endTime: string;
  status: StatusCode;
  attributes: Attributes;
}

export interface RelayLog {
  timestamp: string;
  severity: LogSeverity;
  body: string;
  traceId?: string;
  attributes: Attributes;
}

export interface RelayBatch {
  resource: { serviceName: string; deviceName: string; appVersion: string };
  spans: RelaySpan[];
  logs: RelayLog[];
  dropped: number;
}

/** Port: ships one OTLP JSON payload to the collector. Rejects when the collector does not take it. */
export interface OtlpExporter {
  send(signal: "traces" | "logs", payload: object): Promise<void>;
}

export interface TelemetryRelay {
  /**
   * Converts and hands the batch to the exporter without waiting for it; a failing exporter is counted in
   * a `telemetry.relay_failed` log line, never thrown. Throws `bad_request` only for a timestamp that is
   * not a date, before anything is sent.   */
  relay(batch: RelayBatch): { spans: number; logs: number };
  /** Resolves once every export handed over so far has settled. */
  idle(): Promise<void>;
}

const nanos = (iso: string, where: string): string => {
  const ms = Date.parse(iso);
  if (Number.isNaN(ms)) throw new MemoError("bad_request", `${where}: not a valid timestamp`);
  return (BigInt(ms) * 1_000_000n).toString();
};

function spanRecord(span: RelaySpan, index: number) {
  return {
    traceId: span.traceId,
    spanId: span.spanId,
    ...(span.parentSpanId && { parentSpanId: span.parentSpanId }),
    name: span.name,
    kind: 1,
    startTimeUnixNano: nanos(span.startTime, `spans/${index}/startTime`),
    endTimeUnixNano: nanos(span.endTime, `spans/${index}/endTime`),
    attributes: toOtlpAttributes(span.attributes),
    status: { code: STATUS_CODE[span.status] },
  };
}

function logRecord(entry: RelayLog, index: number) {
  return {
    timeUnixNano: nanos(entry.timestamp, `logs/${index}/timestamp`),
    severityNumber: SEVERITY_NUMBER[entry.severity],
    severityText: SEVERITY_TEXT[entry.severity],
    body: { stringValue: entry.body },
    attributes: toOtlpAttributes(entry.attributes),
    ...(entry.traceId && { traceId: entry.traceId }),
  };
}

/**
 * The OTLP resource every record of the batch shares. A build without a sha (`appVersion` `dev`) is a local build
 * writing to the prod project, so it is `dev` whatever the server's environment is. `host.name` is the device name for the
 * Mac app only.
 */
function resourceOf(resource: RelayBatch["resource"], nodeEnv: string) {
  const environment = resource.appVersion === "dev" ? "dev" : deploymentEnvironmentName(nodeEnv);
  return {
    scope: { name: resource.serviceName },
    resource: {
      attributes: toOtlpAttributes({
        "service.namespace": "iris",
        "service.name": resource.serviceName,
        "service.version": resource.appVersion,
        "device.name": resource.deviceName,
        // The Mac is a host the telemetry contract names; a phone is a `client` and has none.
        ...(resource.serviceName === "iris-macos" && { "host.name": resource.deviceName }),
        "deployment.environment.name": environment,
      }),
    },
  };
}

/** Pure: the OTLP traces and logs payloads of a batch (each absent when the batch has none of that signal). */
export function buildRelayPayloads(
  batch: RelayBatch,
  nodeEnv: string,
): { traces?: object; logs?: object } {
  const { scope, resource } = resourceOf(batch.resource, nodeEnv);
  const spans = batch.spans.map(spanRecord);
  const logs = batch.logs.map(logRecord);
  return {
    ...(spans.length > 0 && {
      traces: { resourceSpans: [{ resource, scopeSpans: [{ scope, spans }] }] },
    }),
    ...(logs.length > 0 && {
      logs: { resourceLogs: [{ resource, scopeLogs: [{ scope, logRecords: logs }] }] },
    }),
  };
}

export function createTelemetryRelay(deps: {
  exporter: OtlpExporter;
  /** The server's `NODE_ENV`: a released build's records take its environment. */
  nodeEnv: string;
  log?: (event: string, fields: Record<string, unknown>) => void;
}): TelemetryRelay {
  const { exporter } = deps;
  const log = deps.log ?? defaultLog;
  const pending = new Set<Promise<void>>();

  const ship = (params: { signal: "traces" | "logs"; payload: object; records: number }) => {
    // Async so the exporter is called now and a synchronous throw is caught like a rejection.
    const sent = (async () => {
      try {
        await exporter.send(params.signal, params.payload);
      } catch (err) {
        log("telemetry.relay_failed", {
          signal: params.signal,
          records: params.records,
          error: err instanceof Error ? err.message : String(err),
        });
      }
    })().finally(() => pending.delete(sent));
    pending.add(sent);
  };

  return {
    relay(batch) {
      const payloads = buildRelayPayloads(batch, deps.nodeEnv);
      const { spans, logs } = { spans: batch.spans.length, logs: batch.logs.length };
      if (payloads.traces) ship({ signal: "traces", payload: payloads.traces, records: spans });
      if (payloads.logs) ship({ signal: "logs", payload: payloads.logs, records: logs });
      // The request span already says a batch arrived; only a client that lost records is news.
      if (batch.dropped > 0) {
        log("telemetry.relayed", {
          service: batch.resource.serviceName,
          spans,
          logs,
          dropped: batch.dropped,
        });
      }
      return { spans, logs };
    },
    async idle() {
      await Promise.all(pending);
    },
  };
}
