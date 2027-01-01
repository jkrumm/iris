import { z } from "zod";
import { log } from "../telemetry/log.js";
import { extractFences } from "./fences.js";

/** More artifacts of one kind in a reply than this: the rest stay code blocks. */
export const MAX_ARTIFACTS = 12;

/** Raw `iris-show` fence body, in UTF-8 bytes, checked before `JSON.parse`. */
export const MAX_SHOW_BYTES = 64 * 1024;

/** `iris-doc` fence body, in UTF-8 bytes: what the model types. */
export const MAX_DOC_BYTES = 200 * 1024;

/** The id of a factory artifact in an `artifact=` key. */
const ARTIFACT_ID = /^artifact_[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;

const title = z.string().min(1).max(200);
const unit = z.string().max(16);
const cell = z.union([z.string(), z.number(), z.boolean(), z.null()]);

/** The status tones of a stat, a list item and a status cell. A callout keeps its own four. */
export const TONES = ["neutral", "info", "success", "warning", "danger"] as const;
const tone = z.enum(TONES);

/** An instant with a zone: `2026-12-16T18:00:00Z` or `…+01:00`; the app words it ("in 2 h") when it is read. */
const instant = z.string().regex(z.core.regexes.datetime({ offset: true }));

/** A status cell: `"<tone>:<label>"`, the tone one of `TONES`, the label at least one character. */
const STATUS_CELL = new RegExp(`^(${TONES.join("|")}):.+$`, "s");

const COLUMN_KINDS = ["text", "number", "status", "time"] as const;

const TableSpec = z
  .strictObject({
    type: z.literal("table"),
    title: title.optional(),
    columns: z.array(z.string().min(1).max(80)).min(1).max(12),
    columnKinds: z.array(z.enum(COLUMN_KINDS)).min(1).max(12).optional(),
    rows: z.array(z.array(cell)).max(200),
  })
  .superRefine((spec, ctx) => {
    for (const [i, row] of spec.rows.entries()) {
      if (row.length !== spec.columns.length) {
        ctx.addIssue({ code: "custom", path: ["rows", i], message: "row length" });
      }
    }
    const kinds = spec.columnKinds;
    if (!kinds) return;
    if (kinds.length !== spec.columns.length) {
      ctx.addIssue({ code: "custom", path: ["columnKinds"], message: "columnKinds length" });
      return;
    }
    for (const [i, row] of spec.rows.entries()) {
      for (const [j, kind] of kinds.entries()) {
        const value = row[j];
        if (value === undefined) continue;
        const ok =
          kind === "status"
            ? typeof value === "string" && STATUS_CELL.test(value)
            : kind === "time"
              ? value === null || (typeof value === "string" && instant.safeParse(value).success)
              : true;
        if (!ok) ctx.addIssue({ code: "custom", path: ["rows", i, j], message: `${kind} cell` });
      }
    }
  });

const ChartSpec = z
  .strictObject({
    type: z.literal("chart"),
    title: title.optional(),
    kind: z.enum(["bar", "line", "area", "pie"]),
    x: z
      .array(z.union([z.string(), z.number()]))
      .min(1)
      .max(100),
    /** `"time"`: every x is an instant, in ascending order, and the axis is a time axis (a label per day, per hour or per date). */
    xKind: z.literal("time").optional(),
    series: z
      .array(
        z.strictObject({
          name: z.string().min(1).max(80),
          values: z.array(z.number().nullable()),
          /** The colour of the line is the tone's, so a series matches the meter row of the same tone. */
          tone: tone.optional(),
        }),
      )
      .min(1)
      .max(8),
    unit: unit.optional(),
    /** Absent: a legend for a pie or a chart of several series. `false` hides it; the rows beside the chart name the series. A pie of up to 8 parts keeps it. */
    legend: z.boolean().optional(),
  })
  .superRefine((spec, ctx) => {
    for (const [i, series] of spec.series.entries()) {
      if (series.values.length !== spec.x.length) {
        ctx.addIssue({ code: "custom", path: ["series", i, "values"], message: "values length" });
      }
    }
    if (spec.kind === "pie" && spec.series.length !== 1) {
      ctx.addIssue({ code: "custom", path: ["series"], message: "pie series" });
    }
    if (spec.xKind !== "time") return;
    if (spec.kind !== "line" && spec.kind !== "area") {
      ctx.addIssue({
        code: "custom",
        path: ["xKind"],
        message: "a time axis is for line and area",
      });
    }
    let previous = Number.NEGATIVE_INFINITY;
    for (const [i, x] of spec.x.entries()) {
      const time =
        typeof x === "string" && instant.safeParse(x).success ? Date.parse(x) : Number.NaN;
      if (Number.isNaN(time) || time < previous) {
        ctx.addIssue({ code: "custom", path: ["x", i], message: "x is an ascending instant" });
        return;
      }
      previous = time;
    }
  });

const StatSpec = z.strictObject({
  type: z.literal("stat"),
  title: title.optional(),
  items: z
    .array(
      z.strictObject({
        label: z.string().min(1).max(80),
        value: z.union([z.string(), z.number()]),
        unit: unit.optional(),
        delta: z.number().optional(),
        hint: z.string().max(200).optional(),
        tone: tone.optional(),
        meter: z.number().min(0).max(1).optional(),
        time: instant.optional(),
        timeLabel: z.string().min(1).max(40).optional(),
      }),
    )
    .min(1)
    .max(8),
});

const ListSpec = z.strictObject({
  type: z.literal("list"),
  title: title.optional(),
  ordered: z.boolean().optional(),
  items: z
    .array(
      z.strictObject({
        text: z.string().min(1).max(500),
        detail: z.string().max(1000).optional(),
        tone: tone.optional(),
        value: z.string().min(1).max(40).optional(),
        time: instant.optional(),
        url: z
          .string()
          .max(2000)
          .regex(/^https?:\/\/\S+$/)
          .optional(),
      }),
    )
    .min(1)
    .max(50),
});

const CalloutSpec = z.strictObject({
  type: z.literal("callout"),
  tone: z.enum(["info", "success", "warning", "danger"]),
  title: title.optional(),
  body: z.string().min(1).max(2000),
});

/** One value of a meters row: a fraction with its text and a meter, or only a text ("no limit"). */
const MeterCell = z.union([
  z.strictObject({ value: z.number().min(0).max(1), text: z.string().min(1).max(40) }),
  z.strictObject({ text: z.string().min(1).max(40) }),
]);

/**
 * Rows of meters, one line of about 30 px each. With `columns` a head line names the cells and, when a row has a `time`, one more
 * column (the last) for the time; without it the row is a progress row: the label, a quiet `note` under it, a meter and its text.
 */
const MetersSpec = z
  .strictObject({
    type: z.literal("meters"),
    title: title.optional(),
    columns: z.array(z.string().min(1).max(40)).min(1).max(4).optional(),
    rows: z
      .array(
        z.strictObject({
          label: z.string().min(1).max(80),
          tone: tone.optional(),
          cells: z.array(MeterCell).min(1).max(3),
          note: z.string().min(1).max(120).optional(),
          time: instant.optional(),
        }),
      )
      .min(1)
      .max(30),
  })
  .superRefine((spec, ctx) => {
    const cells = spec.rows[0]?.cells.length ?? 0;
    for (const [i, row] of spec.rows.entries()) {
      if (row.cells.length !== cells) {
        ctx.addIssue({ code: "custom", path: ["rows", i, "cells"], message: "cells length" });
      }
    }
    if (!spec.columns) return;
    const timed = spec.rows.some((row) => row.time !== undefined);
    if (spec.columns.length !== cells + (timed ? 1 : 0)) {
      ctx.addIssue({ code: "custom", path: ["columns"], message: "columns length" });
    }
  });

const blocks = [TableSpec, ChartSpec, StatSpec, ListSpec, CalloutSpec, MetersSpec] as const;

/** One block of a board: any spec but a board. */
const Block = z.discriminatedUnion("type", blocks);

const BoardSpec = z.strictObject({
  type: z.literal("board"),
  title: title.optional(),
  blocks: z.array(Block).min(1).max(6),
});

/** The body of an ```` ```iris-show ```` fence: one typed spec, unknown keys rejected (the contract the clients render). */
export const ShowSpec = z.discriminatedUnion("type", [...blocks, BoardSpec]);

export type ArtifactKind = "show" | "doc";
export type DocFormat = "markdown" | "html";
type InvalidReason = "too_large" | "bad_json" | "bad_spec" | "bad_info" | "empty";

/**
 * One valid fence of a reply: its own content (`bytes`), or, for `iris-doc artifact=<id>`, the factory artifact it names
 * (`ref`, no bytes: `ReplyAssets` stores a card titled through the `FactoryArtifacts` port).
 */
export type ExtractedArtifact =
  | {
      /** Position among the reply's fences of this kind, counting invalid ones. */
      index: number;
      kind: ArtifactKind;
      title: string | null;
      format: DocFormat | null;
      bytes: Uint8Array;
      ref?: undefined;
    }
  | {
      index: number;
      kind: "doc";
      ref: string;
      title?: undefined;
      format?: undefined;
      bytes?: undefined;
    };

/**
 * The info string of an ```` ```iris-doc ```` fence: `key=value` pairs, a value optionally in double quotes (no escapes),
 * keys `title` (1..200 chars) and `format` (`markdown` | `html`, default `markdown`), or `artifact` alone: the id of a
 * factory artifact (`artifact_<uuid>`), whose title and format come from the factory. Null: unknown or repeated key, unknown
 * format, empty title, `artifact` with another key or a malformed id, or a malformed pair.
 */
export function parseDocInfo(
  info: string,
): { title: string | null; format: DocFormat } | { artifact: string } | null {
  const pair = /([A-Za-z][A-Za-z0-9_-]*)=(?:"([^"]*)"|([^\s"]+))/y;
  const seen = new Map<string, string>();
  let pos = 0;
  while (pos < info.length) {
    if (/\s/.test(info[pos] as string)) {
      pos++;
      continue;
    }
    pair.lastIndex = pos;
    const match = pair.exec(info);
    if (!match) return null;
    const [whole, key = "", quoted, bare] = match;
    pos += whole.length;
    // A pair ends at whitespace or the end: `title="a"b` is malformed.
    if (pos < info.length && !/\s/.test(info[pos] as string)) return null;
    if (seen.has(key)) return null;
    seen.set(key, quoted ?? bare ?? "");
  }
  const ref = seen.get("artifact");
  if (ref !== undefined) {
    return seen.size === 1 && ARTIFACT_ID.test(ref) ? { artifact: ref } : null;
  }
  const keys = new Set(seen.keys());
  keys.delete("title");
  keys.delete("format");
  if (keys.size > 0) return null;
  const docTitle = seen.get("title") ?? null;
  if (docTitle !== null && !title.safeParse(docTitle).success) return null;
  const format = seen.get("format") ?? "markdown";
  if (format !== "markdown" && format !== "html") return null;
  return { title: docTitle, format };
}

/** The content type the asset route serves an artifact with. */
export function artifactContentType(params: {
  kind: ArtifactKind;
  format: DocFormat | null;
}): string {
  if (params.kind === "show") return "application/json";
  return params.format === "html" ? "text/html; charset=utf-8" : "text/markdown; charset=utf-8";
}

type Outcome =
  | { ok: true; artifact: DistributiveOmit<ExtractedArtifact, "index" | "kind"> }
  | { ok: false; reason: InvalidReason; issues?: { path: string; code: string }[] };

type DistributiveOmit<T, K extends PropertyKey> = T extends unknown ? Omit<T, K> : never;

const encoder = new TextEncoder();

/** The table of a valid `iris-show` body; null for another block type or a body the asset pass refuses. */
export function readShowTable(source: string): z.infer<typeof TableSpec> | null {
  const outcome = readShow(source);
  if (!outcome.ok || !("bytes" in outcome.artifact)) return null;
  const spec = JSON.parse(new TextDecoder().decode(outcome.artifact.bytes)) as z.infer<
    typeof ShowSpec
  >;
  return spec.type === "table" ? spec : null;
}

function readShow(source: string): Outcome {
  if (encoder.encode(source).byteLength > MAX_SHOW_BYTES) return { ok: false, reason: "too_large" };
  let json: unknown;
  try {
    json = JSON.parse(source);
  } catch {
    return { ok: false, reason: "bad_json" };
  }
  const parsed = ShowSpec.safeParse(json);
  if (!parsed.success) {
    // Paths and codes only: zod messages can echo the offending value.
    const issues = parsed.error.issues
      .slice(0, 10)
      .map((issue) => ({ path: issue.path.join("."), code: issue.code }));
    return { ok: false, reason: "bad_spec", issues };
  }
  return {
    ok: true,
    artifact: {
      title: parsed.data.title ?? null,
      format: null,
      bytes: encoder.encode(JSON.stringify(parsed.data)),
    },
  };
}

function readDoc(info: string, source: string): Outcome {
  const parsedInfo = parseDocInfo(info);
  if (!parsedInfo) return { ok: false, reason: "bad_info" };
  // The body of a reference is ignored: the factory has the document.
  if ("artifact" in parsedInfo) return { ok: true, artifact: { ref: parsedInfo.artifact } };
  const bytes = encoder.encode(source);
  if (bytes.byteLength > MAX_DOC_BYTES) return { ok: false, reason: "too_large" };
  if (source.trim() === "") return { ok: false, reason: "empty" };
  return { ok: true, artifact: { title: parsedInfo.title, format: parsedInfo.format, bytes } };
}

/** One fence's validation alone, without logging: null when it is invalid, else the title it announces. */
export function readArtifact(params: {
  kind: ArtifactKind;
  info: string;
  source: string;
}): { title: string | null } | null {
  const outcome =
    params.kind === "show" ? readShow(params.source) : readDoc(params.info, params.source);
  return outcome.ok ? { title: outcome.artifact.title ?? null } : null;
}

/**
 * The valid artifacts of a reply: its top-level `iris-show` and `iris-doc` fences (kind, then document order). An invalid
 * fence stays a code block and logs `reply.artifact_invalid`; an `iris-doc artifact=<id>` fence comes back as a `ref` entry; past `MAX_ARTIFACTS` per kind the rest are ignored
 * (`reply.artifacts_capped`). Pure apart from logging.
 */
export function extractReplyArtifacts(params: {
  memoId: string;
  replyText: string;
}): ExtractedArtifact[] {
  const { memoId, replyText } = params;
  const fences = extractFences(replyText);
  const out: ExtractedArtifact[] = [];
  for (const [kind, lang] of [
    ["show", "iris-show"],
    ["doc", "iris-doc"],
  ] as const) {
    const ofKind = fences.filter((fence) => fence.lang === lang);
    if (ofKind.length > MAX_ARTIFACTS) {
      log("reply.artifacts_capped", {
        memo_id: memoId,
        kind,
        total: ofKind.length,
        cap: MAX_ARTIFACTS,
      });
    }
    for (const [index, fence] of ofKind.slice(0, MAX_ARTIFACTS).entries()) {
      const outcome = kind === "show" ? readShow(fence.source) : readDoc(fence.info, fence.source);
      if (!outcome.ok) {
        log("reply.artifact_invalid", {
          memo_id: memoId,
          kind,
          index,
          reason: outcome.reason,
          ...(outcome.issues && { issues: outcome.issues }),
        });
        continue;
      }
      const { artifact } = outcome;
      out.push(
        artifact.ref === undefined
          ? { index, kind, ...artifact }
          : { index, kind: "doc", ...artifact },
      );
    }
  }
  return out;
}
