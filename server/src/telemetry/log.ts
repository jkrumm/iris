import { createLog, type LogLine } from "basalt-server/telemetry";
import { severityFor } from "./log-format.js";
import { SCOPE } from "./trace.js";

type Fields = Record<string, unknown>;

const logger = createLog({
  scope: SCOPE,
  // The console line's shape is what fetch-bench, dozzle and the doc-quoted log lines depend on: createLog hands its
  // line to this function, and the record goes out in the active context (additive: the event name is its body).
  console: ({ message, attributes }: LogLine) => {
    console.log(JSON.stringify({ ts: new Date().toISOString(), event: message, ...attributes }));
  },
});

export function log(event: string, fields: Fields = {}): void {
  logger[severityFor(event, fields)](event, fields);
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
