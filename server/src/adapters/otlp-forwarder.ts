import type { OtlpExporter } from "../telemetry/relay.js";

// The wire of the client relay only: an app's records keep their own resource, ids and timestamps, which the SDK
// behind `startTelemetry` (the server's own records) cannot replay.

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
  fetch?: ((url: string, init: RequestInit) => Promise<Response>) | undefined;
}): OtlpExporter {
  const { endpoint, headers = {}, fetch: send = fetch } = params;
  let inFlight = 0;
  return {
    async send(signal, payload) {
      if (!endpoint) return;
      if (inFlight >= MAX_IN_FLIGHT) {
        throw new Error(`${signal} export skipped: ${MAX_IN_FLIGHT} posts already in flight`);
      }
      inFlight++;
      try {
        const res = await send(`${endpoint.replace(/\/+$/, "")}/v1/${signal}`, {
          method: "POST",
          // content-type last: the configured headers cannot override it.
          headers: { ...headers, "content-type": "application/json" },
          body: JSON.stringify(payload),
          signal: AbortSignal.timeout(TIMEOUT_MS),
        });
        if (!res.ok) {
          throw new Error(`collector did not accept the ${signal} batch: ${res.status}`);
        }
      } finally {
        inFlight--;
      }
    },
  };
}
