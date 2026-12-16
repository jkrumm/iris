import { Elysia } from "elysia";
import { configured, MemoError } from "../memo/errors.js";
import { MAX_UPLOAD_BYTES, type Images } from "../media/images.js";
import type { deviceAuth } from "./auth.js";
import { readBoundedBytes } from "./read-bounded.js";
import { ErrorBody, TooLargeError, UploadResponse } from "./schemas.js";

/** The content types an upload may name; the bytes decide what the image is, so a generic type is let through too. */
const UPLOAD_TYPES = new Set(["image/png", "image/jpeg", "image/webp", "application/octet-stream"]);

/**
 * `POST /uploads`: one image as raw bytes. The body is read here, after the guard and the content type, and cut at
 * `MAX_UPLOAD_BYTES`. What the bytes are is read from their first bytes, never from the header or a file name.
 */
export function uploadRoutes(deps: {
  images: Images | undefined;
  auth: ReturnType<typeof deviceAuth>;
}) {
  const { images, auth } = deps;

  return new Elysia({ prefix: "/uploads" }).use(auth).post(
    "/",
    {
      // Raw bytes: no JSON/form parser may touch the body.
      parse: "none",
      response: { 200: UploadResponse, 400: ErrorBody, 413: TooLargeError, 503: ErrorBody },
    },
    async ({ request }) => {
      const service = configured(images, "uploads");
      const type = request.headers.get("content-type")?.split(";")[0]?.trim().toLowerCase();
      if (!type || !UPLOAD_TYPES.has(type)) {
        throw new MemoError(
          "bad_request",
          "content-type must be image/png, image/jpeg or image/webp",
        );
      }
      return service.upload(await readBoundedBytes(request, MAX_UPLOAD_BYTES, "image"));
    },
  );
}
