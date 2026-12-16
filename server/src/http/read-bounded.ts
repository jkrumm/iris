import { MemoError } from "../memo/errors.js";

/**
 * Reads the request body into one buffer, giving up the moment it exceeds `max` bytes. The
 * Content-Length header is only a shortcut: a client can lie, so the byte count is the guard.
 * `what` names the body in the 413 message ("<what> exceeds <max> bytes").
 */
export async function readBoundedBytes(
  request: Request,
  max: number,
  what: string,
): Promise<Uint8Array> {
  const tooLarge = () =>
    new MemoError("too_large", `${what} exceeds ${max} bytes`, { maxBytes: max });
  const declared = Number(request.headers.get("content-length"));
  if (declared > max) throw tooLarge();

  const reader = request.body?.getReader();
  if (!reader) return new Uint8Array();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (let part = await reader.read(); !part.done; part = await reader.read()) {
    total += part.value.byteLength;
    if (total > max) {
      await reader.cancel();
      throw tooLarge();
    }
    chunks.push(part.value);
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return bytes;
}
