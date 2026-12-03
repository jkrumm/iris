import { logs, SeverityNumber } from "basalt-server/telemetry";
import { severityFor, toLogAttributes, type LogSeverity } from "./log-format.js";
import { SCOPE } from "./trace.js";

type Fields = Record<string, unknown>;

const SEVERITY: Record<LogSeverity, { severityNumber: SeverityNumber; severityText: string }> = {
  info: { severityNumber: SeverityNumber.INFO, severityText: "INFO" },
  warn: { severityNumber: SeverityNumber.WARN, severityText: "WARN" },
  error: { severityNumber: SeverityNumber.ERROR, severityText: "ERROR" },
};

// The console line's shape is what fetch-bench, dozzle and the doc-quoted log lines depend on. The OTLP record is
// additive (the event name is its body; inside a span it carries the trace and span id) and a no-op without an endpoint.
export function log(event: string, fields: Fields = {}): void {
  console.log(JSON.stringify({ ts: new Date().toISOString(), event, ...fields }));
  logs.getLogger(SCOPE).emit({
    ...SEVERITY[severityFor(event, fields)],
    body: event,
    attributes: toLogAttributes(fields),
  });
}

/**
 * Where the lifecycle writes: its lines keep the server's own record shape, a crash keeps the event names
 * `process.uncaughtException` / `process.unhandledRejection` and a failed or stuck drain `shutdown.failed`.
 */
export const lifecycleConsole = {
  log(line: string): void {
    log("process.lifecycle", { line });
  },
  error(line: string): void {
    const crash = /^(uncaughtException|unhandledRejection): /.exec(line)?.[1];
    const other = line.startsWith("drain: ") ? "shutdown.failed" : "lifecycle.failed";
    log(crash ? `process.${crash}` : other, { error: line });
  },
};
