import { z } from "zod";
import type { FactoryArtifacts } from "../ports/factory-artifacts.js";
import { log } from "../telemetry/log.js";

/**
 * Memory protection: the answer carries the whole content beside the title, and the sampled factory reports run to 967 KB
 * (inline screenshots as data: images). A longer body is cut off and reads as no title.
 */
const MAX_BODY_BYTES = 2 * 1024 * 1024 + 64 * 1024;
const DEFAULT_TIMEOUT_MS = 10_000;

/** The part of `GET /v1/artifacts/:id` Iris reads; the factory sends more. */
const Answer = z.object({ artifact: z.object({ title: z.string() }) });

export interface FactoryArtifactsOptions {
  /** The factory server, loopback: `http://127.0.0.1:7793`. */
  url: string;
  /** The factory's read token: it can read and never write. */
  token: string;
  fetch?: typeof fetch;
  /** A hang guard over the request and its body; tests shorten it. */
  timeoutMs?: number;
}

/** The body as bytes, or null once it passes `limit`: the rest is never read. */
async function readCapped(res: Response, limit: number) {
  if (!res.body) return new Uint8Array();
  const reader = res.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > limit) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return bytes;
}

/**
 * Iris's one read of the software factory: an artifact's title, with the read token. A failure logs its reason (a status or a
 * name), never the token, the content or a response body. `id` is validated by the fence parser; nothing else goes into the
 * path.
 */
export function createFactoryArtifacts(opts: FactoryArtifactsOptions): FactoryArtifacts {
  const doFetch = opts.fetch ?? fetch;
  const base = opts.url.replace(/\/+$/, "");
  const timeoutMs = opts.timeoutMs ?? DEFAULT_TIMEOUT_MS;

  const unavailable = (ref: string, reason: string | number) => {
    log("factory.artifact_unavailable", { ref, reason });
    return null;
  };

  return {
    async title(id) {
      let body: Uint8Array | null;
      try {
        const res = await doFetch(`${base}/v1/artifacts/${encodeURIComponent(id)}`, {
          headers: { authorization: `Bearer ${opts.token}`, accept: "application/json" },
          redirect: "error",
          signal: AbortSignal.timeout(timeoutMs),
        });
        if (!res.ok) {
          await res.body?.cancel();
          return unavailable(id, res.status);
        }
        body = await readCapped(res, MAX_BODY_BYTES);
      } catch (err) {
        return unavailable(id, err instanceof Error ? err.name : "error");
      }
      if (body === null) return unavailable(id, "too_large");

      let json: unknown;
      try {
        json = JSON.parse(new TextDecoder().decode(body));
      } catch {
        return unavailable(id, "not_json");
      }
      const parsed = Answer.safeParse(json);
      return parsed.success ? parsed.data.artifact.title : unavailable(id, "unexpected_shape");
    },
  };
}
