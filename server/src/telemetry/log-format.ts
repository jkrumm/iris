// Pure mapping helpers for `log()` records: no environment and no telemetry import.

/** `deployment.environment.name` for a `NODE_ENV`: production is `prod`, every other environment is `dev`. */
export function deploymentEnvironmentName(nodeEnv: string): "prod" | "dev" {
  return nodeEnv === "production" ? "prod" : "dev";
}

export type LogSeverity = "info" | "warn" | "error";

/**
 * Error: the event ends in `.error` or `.failed`, or is an uncaught exception or rejection (`lifecycleConsole` in log.ts names
 * them). Warn: its fields carry a truthy `error`. Info: everything else.
 */
export function severityFor(event: string, fields: Record<string, unknown> = {}): LogSeverity {
  if (
    event.endsWith(".error") ||
    event.endsWith(".failed") ||
    event.includes("uncaughtException") ||
    event.includes("unhandledRejection")
  ) {
    return "error";
  }
  return fields["error"] ? "warn" : "info";
}
