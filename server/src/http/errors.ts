import { Elysia, NotFound, ParseError, ValidationError } from "elysia";
import { MemoError, type MemoErrorCode } from "../memo/errors.js";
import { log } from "../telemetry/log.js";

const STATUS: Record<MemoErrorCode, number> = {
  not_found: 404,
  conflict: 409,
  bad_state: 409,
  not_running: 409,
  missing_segments: 422,
  unknown_image: 422,
  too_large: 413,
  bad_request: 400,
  unavailable: 503,
  destination_unavailable: 409,
  forbidden: 403,
  rate_limited: 429,
};

/** A body whose content type no parser reads: Elysia 2 throws a bare 415 status, not an `Error`. */
const isUnsupportedMediaType = (error: unknown) =>
  typeof error === "object" && error !== null && "status" in error && error.status === 415;

/** The status Elysia answers a thrown value with: its numeric `status` property, else 500. */
const statusOf = (error: unknown): number => {
  if (typeof error !== "object" || error === null || !("status" in error)) return 500;
  return typeof error.status === "number" ? error.status : 500;
};

/**
 * The single MemoError → HTTP mapping. Body shape is `{error: <code>, message}`, plus `missing`
 * for `missing_segments`, `unknown` for `unknown_image` and `maxBytes` for `too_large`. Schema and parse failures become
 * `bad_request` too. Anything else (401 from the guard, unknown routes, bugs) keeps Elysia's default;
 * a thrown `Error` that answers 500 or more also writes one `http.error` line with its class and route, never its message.
 *
 * Bodies are parsed before the guard runs, so a parse failure of a request that is not `authenticated` is answered 401
 * here (only `/v1` routes take a body).
 */
export const httpErrors = (authenticated: (request: Request) => boolean) =>
  new Elysia({ name: "http-errors" }).onError("global", ({ error, request, route, path, set }) => {
    if (error instanceof MemoError) {
      set.status = STATUS[error.code];
      return {
        error: error.code,
        message: error.message,
        ...(error.payload.missing && { missing: error.payload.missing }),
        ...(error.payload.unknown && { unknown: error.payload.unknown }),
        ...(error.payload.maxBytes !== undefined && { maxBytes: error.payload.maxBytes }),
      };
    }
    if (error instanceof ValidationError) {
      const detail = error.errors[0];
      set.status = 400;
      return {
        error: "bad_request",
        message: detail
          ? `${detail.instancePath || "request"}: ${detail.message}`
          : "invalid request",
      };
    }
    if (error instanceof NotFound) {
      set.status = 404;
      return "NOT_FOUND";
    }
    if (error instanceof ParseError || isUnsupportedMediaType(error)) {
      if (!authenticated(request)) {
        set.status = 401;
        return "Unauthorized";
      }
      set.status = 400;
      return {
        error: "bad_request",
        message:
          error instanceof ParseError ? "unparseable request body" : "unsupported content type",
      };
    }
    if (error instanceof Error && statusOf(error) >= 500) {
      log("http.error", {
        error_type: error.constructor.name,
        route: route ?? path,
        aborted: request.signal.aborted,
      });
    }
    return undefined;
  });
