import { z } from "zod";
import type {
  FactoryArtifacts,
  FactoryDocument,
  FactoryDocumentTooLarge,
  FactoryView,
  ViewAnswer,
} from "../ports/factory-artifacts.js";
import { log } from "../telemetry/log.js";

/**
 * The body cap is memory protection, not the content cap: the JSON wraps the content (title, revision, image hosts) and
 * escapes it. It holds twice the content cap plus room for the envelope, which covers the ordinary escapes (a quote, a
 * backslash and a newline are two bytes). A document of mostly control characters (six bytes each) can outgrow it and then
 * reads as `tooLarge` without a title: the stub still links the Console.
 */
const ENVELOPE_BYTES = 64 * 1024;
const DEFAULT_TIMEOUT_MS = 10_000;

/** The part of `GET /v1/artifacts/:id` Iris reads; the factory sends more. Markdown and html are served as files, a view as figures. */
const Answer = z.object({
  content: z.string(),
  artifact: z.object({ title: z.string(), format: z.enum(["markdown", "html", "view"]) }),
});

const scalar = z.union([z.string(), z.number(), z.boolean(), z.null()]);
const blockBase = {
  title: z.string().optional(),
  status: z.enum(["ok", "degraded"]),
  bindings: z.array(z.object({ label: z.string(), status: z.string() })),
};

/** The part of `GET /v1/artifacts/:id/view` Iris reads (the factory's ResolvedView); unknown keys are dropped. */
const ViewBody = z.object({
  title: z.string(),
  blocks: z.array(
    z.discriminatedUnion("block", [
      z.object({ ...blockBase, block: z.enum(["Headline", "Text"]), text: z.string().optional() }),
      z.object({
        ...blockBase,
        block: z.literal("StatRow"),
        stats: z
          .array(z.object({ label: z.string(), value: scalar, unit: z.string().optional() }))
          .optional(),
      }),
      z.object({
        ...blockBase,
        block: z.literal("BarList"),
        unit: z.string().optional(),
        rows: z.array(z.object({ label: scalar, value: z.number() })).optional(),
      }),
      z.object({
        ...blockBase,
        block: z.literal("Lines"),
        series: z
          .array(
            z.object({
              label: z.string(),
              points: z.array(z.object({ x: scalar, y: z.number() })),
            }),
          )
          .optional(),
      }),
      z.object({
        ...blockBase,
        block: z.literal("Heatmap"),
        cells: z.array(z.object({ x: scalar, y: scalar, value: z.number() })).optional(),
      }),
      z.object({
        ...blockBase,
        block: z.literal("DataTable"),
        columns: z.array(z.string()).optional(),
        rows: z.array(z.array(scalar)).optional(),
      }),
      z.object({ ...blockBase, block: z.literal("ChainView") }),
    ]),
  ),
});

export interface FactoryArtifactsOptions {
  /** The factory server, loopback: `http://127.0.0.1:7793`. */
  url: string;
  /** The factory's read token: it can read and never write. */
  token: string;
  /** The Console's base; `consoleUrl(id)` is `<consoleUrl>/artifacts/<id>`. */
  consoleUrl: string;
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
      return { overflow: total };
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
 * Iris's one call to the software factory: a read of an artifact's content with the read token, and for a view artifact one
 * more read of the same artifact's figures (`GET /v1/artifacts/:id/view`, same token, same caps; the view's spec in the
 * first answer is not used). A document over `maxBytes`
 * is `tooLarge` (its title, its size, no content); a body that outgrows twice `maxBytes` plus the envelope is cut off and
 * answers `tooLarge` without a title. Unknown, forbidden, unreachable, slow, not markdown, html or a view: null. A failure logs
 * its reason (a status or a name), never the token, the content or a response body. `id` is validated by the fence
 * parser; nothing else goes into the path.
 */
export function createFactoryArtifacts(opts: FactoryArtifactsOptions): FactoryArtifacts {
  const doFetch = opts.fetch ?? fetch;
  const base = opts.url.replace(/\/+$/, "");
  const consoleBase = opts.consoleUrl.replace(/\/+$/, "");
  const timeoutMs = opts.timeoutMs ?? DEFAULT_TIMEOUT_MS;

  const unavailable = (ref: string, reason: string | number) => {
    log("factory.artifact_unavailable", { ref, reason });
    return null;
  };

  /** The body of `path` as bytes or `{overflow}`; null (logged) when the request failed. */
  async function get(id: string, path: string, limit: number) {
    try {
      const res = await doFetch(`${base}${path}`, {
        headers: { authorization: `Bearer ${opts.token}`, accept: "application/json" },
        redirect: "error",
        signal: AbortSignal.timeout(timeoutMs),
      });
      if (!res.ok) {
        await res.body?.cancel();
        return unavailable(id, res.status);
      }
      return await readCapped(res, limit);
    } catch (err) {
      return unavailable(id, err instanceof Error ? err.name : "error");
    }
  }

  const parseJson = (id: string, body: Uint8Array): unknown => {
    try {
      return JSON.parse(new TextDecoder().decode(body));
    } catch {
      return unavailable(id, "not_json");
    }
  };

  /** The figures of a view artifact, or null (logged). */
  async function readView(id: string, limit: number): Promise<ViewAnswer | null> {
    const body = await get(id, `/v1/artifacts/${encodeURIComponent(id)}/view`, limit);
    if (body === null) return null;
    if ("overflow" in body) return unavailable(id, "view_too_large");
    const json = parseJson(id, body);
    if (json === null) return null;
    const parsed = ViewBody.safeParse(json);
    return parsed.success ? parsed.data : unavailable(id, "unexpected_shape");
  }

  return {
    async read(
      id,
      { maxBytes },
    ): Promise<FactoryDocument | FactoryView | FactoryDocumentTooLarge | null> {
      const limit = 2 * maxBytes + ENVELOPE_BYTES;
      const body = await get(id, `/v1/artifacts/${encodeURIComponent(id)}`, limit);
      if (body === null) return null;
      if ("overflow" in body) return { tooLarge: true, title: "", bytes: body.overflow };

      const json = parseJson(id, body);
      if (json === null) return null;
      const parsed = Answer.safeParse(json);
      if (!parsed.success) return unavailable(id, "unexpected_shape");

      const { content, artifact } = parsed.data;
      if (artifact.format === "view") {
        const view = await readView(id, limit);
        return view && { title: artifact.title, view };
      }
      const bytes = new TextEncoder().encode(content);
      if (bytes.byteLength > maxBytes) {
        return { tooLarge: true, title: artifact.title, bytes: bytes.byteLength };
      }
      return { title: artifact.title, format: artifact.format, bytes };
    },
    consoleUrl: (id) => `${consoleBase}/artifacts/${encodeURIComponent(id)}`,
  };
}
