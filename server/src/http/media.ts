import { Elysia } from "elysia";
import { createHash } from "node:crypto";
import { configured } from "../memo/errors.js";
import type { MemoMedia } from "../memo/media.js";
import type { Recording } from "../ports/audio.js";
import type { deviceAuth } from "./auth.js";
import { AssetParams, ErrorBody, ImageParams, MemoIdParams, SpeechQuery } from "./schemas.js";

// Building the recording or synthesizing speech can outlast Bun's 10 s idle timeout, which counts
// silence on the socket. Bun accepts at most 255 seconds.
const BUILD_TIMEOUT_SECONDS = 120;

type ByteRange = { start: number; end: number };

/**
 * One `bytes=` range against a body of `size` bytes, ends inclusive. Null means "serve the whole
 * body": no header, a malformed or multi-range one (RFC 9110 lets a server ignore those).
 * "unsatisfiable" is a well-formed range that starts past the end (416).
 */
export function parseRange(
  header: string | null,
  size: number,
): ByteRange | "unsatisfiable" | null {
  const match = header ? /^bytes=(\d*)-(\d*)$/.exec(header.trim()) : null;
  if (!match) return null;
  const [, first = "", last = ""] = match;
  if (first === "" && last === "") return null;
  if (first === "") {
    const suffix = Number(last);
    if (suffix === 0 || size === 0) return "unsatisfiable";
    return { start: Math.max(size - suffix, 0), end: size - 1 };
  }
  const start = Number(first);
  if (start >= size) return "unsatisfiable";
  const end = last === "" ? size - 1 : Math.min(Number(last), size - 1);
  return end < start ? null : { start, end };
}

/** 200 whole, 206 with `Content-Range`, or 416, always advertising `Accept-Ranges`. */
function rangedResponse(params: { request: Request; body: Recording; type: string }): Response {
  const { request, body, type } = params;
  const { size } = body;
  const base = { "content-type": type, "accept-ranges": "bytes" };
  const range = parseRange(request.headers.get("range"), size);

  if (range === "unsatisfiable") {
    return new Response(null, {
      status: 416,
      headers: { ...base, "content-range": `bytes */${size}` },
    });
  }
  if (!range) {
    return new Response(body.slice(0, size), {
      headers: { ...base, "content-length": String(size) },
    });
  }
  return new Response(body.slice(range.start, range.end + 1), {
    status: 206,
    headers: {
      ...base,
      "content-length": String(range.end - range.start + 1),
      "content-range": `bytes ${range.start}-${range.end}/${size}`,
    },
  });
}

/** A strong validator of the bytes as served: a document whose images changed or went missing gets a new one under the same id. */
const etagOf = (bytes: Uint8Array) =>
  `"${createHash("sha256").update(bytes).digest("hex").slice(0, 32)}"`;

/** Whether an `If-None-Match` header names the entity tag (a weak tag matches by its opaque part, `*` matches anything). */
const matchesEtag = (header: string | null, etag: string) =>
  header !== null &&
  header
    .split(",")
    .map((candidate) => candidate.trim().replace(/^W\//, ""))
    .some((candidate) => candidate === "*" || candidate === etag);

/** `GET /memos/:id/audio` (range-aware, for AVPlayer scrubbing), `GET /memos/:id/speech` and `GET /memos/:id/assets/:assetId`. */
export function mediaRoutes(deps: {
  media: MemoMedia | undefined;
  auth: ReturnType<typeof deviceAuth>;
}) {
  const { media, auth } = deps;
  const errors = { 404: ErrorBody, 409: ErrorBody, 503: ErrorBody };

  return new Elysia({ prefix: "/memos" })
    .use(auth)
    .get(
      "/:id/audio",
      { params: MemoIdParams, response: errors },
      async ({ params, request, server }) => {
        server?.timeout(request, BUILD_TIMEOUT_SECONDS);
        const body = await configured(media, "media").recording(params.id);
        return rangedResponse({ request, body, type: "audio/mp4" });
      },
    )
    .get(
      "/:id/speech",
      { params: MemoIdParams, query: SpeechQuery, response: { ...errors, 400: ErrorBody } },
      async ({ params, query, request, server }) => {
        server?.timeout(request, BUILD_TIMEOUT_SECONDS);
        const bytes = await configured(media, "media").speech(params.id, query.variant);
        return new Response(bytes, {
          headers: { "content-type": "audio/mpeg", "content-length": String(bytes.byteLength) },
        });
      },
    )
    .get(
      "/:id/images/:index",
      { params: ImageParams, response: errors },
      async ({ params, request }) => {
        const { bytes, type } = await configured(media, "media").image(
          params.id,
          Number(params.index),
        );
        // The stored copy is named by the hash of what was uploaded and is never rewritten, but it goes with its memo: private, revalidated.
        const etag = etagOf(bytes);
        const headers = { etag, "cache-control": "private, no-cache" };
        if (matchesEtag(request.headers.get("if-none-match"), etag)) {
          return new Response(null, { status: 304, headers });
        }
        return new Response(bytes, {
          headers: {
            ...headers,
            "content-type": type,
            "content-length": String(bytes.byteLength),
            "x-content-type-options": "nosniff",
          },
        });
      },
    )
    .get(
      "/:id/assets/:assetId",
      { params: AssetParams, response: errors },
      async ({ params, request }) => {
        const { bytes, type, inlined } = await configured(media, "media").asset(
          params.id,
          params.assetId,
        );
        const etag = etagOf(bytes);
        const headers = {
          etag,
          // An asset id is never reused (a new reply renders under new ids), so the file never changes; a document that shows
          // uploaded images is the exception: an image can go missing, so it is revalidated by its entity tag.
          "cache-control": inlined ? "private, no-cache" : "private, max-age=31536000, immutable",
        };
        if (matchesEtag(request.headers.get("if-none-match"), etag)) {
          return new Response(null, { status: 304, headers });
        }
        return new Response(bytes, {
          headers: {
            ...headers,
            "content-type": type,
            "content-length": String(bytes.byteLength),
            "x-content-type-options": "nosniff",
            // An SVG opened on its own must not run script or load anything; Pele's inline styles are all it needs.
            ...(type === "image/svg+xml" && {
              "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'",
            }),
            // An HTML document opened on its own runs in a sandbox: no script, no network, no navigation, inline styles and data: images only.
            ...(type.startsWith("text/html") && {
              "content-security-policy":
                "sandbox; default-src 'none'; style-src 'unsafe-inline'; img-src data:",
            }),
          },
        });
      },
    );
}
