import { createOtlpSender } from "basalt-server/telemetry";
import type { OtlpExporter } from "../telemetry/relay.js";

// The wire of the client relay only: an app's records keep their own resource, ids and timestamps, which the SDK
// behind `startTelemetry` (the server's own records) cannot replay. basalt-server's sender does the POST; this file
// keeps the relay's encoding and turns each outcome into the rejection the relay counts.

export const MAX_IN_FLIGHT = 4;
const TIMEOUT_MS = 5_000;

/**
 * Posts one OTLP JSON payload to the collector. Resolves without an endpoint (nothing to send); rejects when the
 * collector is unreachable or refuses the batch, and without a request while MAX_IN_FLIGHT posts are outstanding, so
 * a slow collector cannot pile them up.
 */
export function createOtlpForwarder(params: {
  endpoint: string | undefined;
  headers?: Record<string, string> | undefined;
}): OtlpExporter {
  const sender = createOtlpSender({
    endpoint: params.endpoint,
    headers: params.headers,
    timeoutMs: TIMEOUT_MS,
    maxInFlight: MAX_IN_FLIGHT,
  });
  return {
    async send(signal, payload) {
      const result = await sender.send({ signal, encoding: "json", body: JSON.stringify(payload) });
      switch (result.outcome) {
        case "accepted":
        case "disabled":
          return;
        case "busy":
          throw new Error(`${signal} export skipped: ${MAX_IN_FLIGHT} posts already in flight`);
        case "refused":
          throw new Error(`collector did not accept the ${signal} batch: ${result.status}`);
        case "timeout":
        case "unreachable":
          throw new Error(`${signal} export failed: ${result.outcome}: ${result.error}`);
        default:
          throw new Error(
            `${signal} export failed: unknown sender outcome ${JSON.stringify(result)}`,
          );
      }
    },
  };
}
