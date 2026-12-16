import { Elysia } from "elysia";
import { Compile } from "typebox/compile";
import { configured, MemoError } from "../memo/errors.js";
import { TELEMETRY_MAX_BYTES, TELEMETRY_MAX_RECORDS } from "../telemetry/limits.js";
import type { TelemetryRelay } from "../telemetry/relay.js";
import type { deviceAuth } from "./auth.js";
import { readBoundedBytes } from "./read-bounded.js";
import { ErrorBody, TelemetryBatch, TelemetryResponse, TooLargeError } from "./schemas.js";

const checkBatch = Compile(TelemetryBatch);

function parseBatch(text: string) {
  let json: unknown;
  try {
    json = JSON.parse(text);
  } catch {
    throw new MemoError("bad_request", "unparseable request body");
  }
  if (!checkBatch.Check(json)) {
    const [detail] = checkBatch.Errors(json);
    throw new MemoError(
      "bad_request",
      detail ? `${detail.instancePath || "request"}: ${detail.message}` : "invalid request",
    );
  }
  return json;
}

/**
 * `POST /telemetry`: the client span/log relay (TDD §8). The body is read and validated here rather than by
 * Elysia's parser so the guard answers 401 before any byte is read, and so an oversized body is cut off at the
 * limit. The records are exported in the background; the answer does not wait for the collector.
 */
export function telemetryRoutes(deps: {
  telemetry: TelemetryRelay | undefined;
  auth: ReturnType<typeof deviceAuth>;
}) {
  const { telemetry, auth } = deps;

  return new Elysia().use(auth).post(
    "/telemetry",
    {
      // The handler streams and validates the body itself (see above).
      parse: "none",
      response: { 202: TelemetryResponse, 400: ErrorBody, 413: TooLargeError, 503: ErrorBody },
    },
    async ({ request, device, set }) => {
      const relay = configured(telemetry, "telemetry");
      const batch = parseBatch(
        Buffer.from(
          await readBoundedBytes(request, TELEMETRY_MAX_BYTES, "telemetry batch"),
        ).toString("utf8"),
      );
      if (batch.spans.length + batch.logs.length > TELEMETRY_MAX_RECORDS) {
        throw new MemoError(
          "bad_request",
          `a batch carries at most ${TELEMETRY_MAX_RECORDS} spans and logs together`,
        );
      }
      const accepted = relay.relay(batch, device);
      set.status = 202;
      return { accepted };
    },
  );
}
