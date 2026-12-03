import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { z } from "zod";
import { estimateTranscribeCostUsd } from "../memo/pricing.js";
import type { AudioCombiner } from "../ports/audio.js";
import { fetchFailure, hangGuardFailure, httpFailure, TransientError } from "../ports/transient.js";
import type { Transcriber, TranscriptionResult } from "../ports/transcriber.js";
import { log } from "../telemetry/log.js";
import { withSpan, type Span } from "../telemetry/trace.js";
import { RUN_ID_ATTR, type AudioDoorClient } from "./audio-door-client.js";

const MODEL = "voxtral-mini-transcribe-3-0";
// A hang guard, not a budget: long recordings are chunked and transcribed server-side.
const TIMEOUT_MS = 1_800_000;
const BODY_MAX = 300;
const STDERR_TAIL = 500;
// Slow is not stuck: on a loaded host a concat that takes seconds can take minutes, so ffmpeg is killed
// for standing still, with a far ceiling behind that. ffprobe prints nothing until it is done.
const FFMPEG_IDLE_MS = 60_000;
const FFMPEG_CEILING_MS = 900_000;
const FFPROBE_TIMEOUT_MS = 120_000;

export interface ConcatOptions {
  /** Kills ffmpeg when its output position stands still this long; tests shorten it. */
  idleMs?: number;
  /** Kills ffmpeg when it runs longer than this, moving or not; tests shorten it. */
  ceilingMs?: number;
}

export type ConcatFn = (
  paths: string[],
  opts?: ConcatOptions,
) => Promise<{ bytes: Uint8Array; seconds: number }>;

export interface AudioDoorTranscriberOptions {
  client: AudioDoorClient;
  concat?: ConcatFn;
  /** The hang guard; tests shorten it. */
  timeoutMs?: number;
}

const TranscriptionResponse = z.object({ text: z.string() });

/**
 * Reads ffmpeg's `-progress` lines and calls `onMove` when the output position changes. The lines
 * alone prove nothing: ffmpeg's main thread prints them every 0.5 s also while the pipeline is stalled.
 */
function watchProgress(onMove: () => void): (text: string) => void {
  const seen = new Map<string, string>();
  let partial = "";
  return (text) => {
    const lines = (partial + text).split("\n");
    partial = lines.pop() ?? "";
    for (const line of lines) {
      const [key = "", value = ""] = line.split("=");
      if (key !== "out_time_us" && key !== "total_size") continue;
      if (seen.get(key) === value) continue;
      seen.set(key, value);
      onMove();
    }
  };
}

async function drain(
  stream: ReadableStream<Uint8Array>,
  onText?: (text: string) => void,
): Promise<string> {
  const decoder = new TextDecoder();
  let all = "";
  for await (const chunk of stream) {
    const text = decoder.decode(chunk, { stream: true });
    all += text;
    onText?.(text);
  }
  return all + decoder.decode();
}

/** With `idleMs` the command must report ffmpeg progress on stdout (`-progress pipe:1`). */
async function run(
  cmd: string[],
  { ceilingMs, idleMs }: { ceilingMs: number; idleMs?: number },
): Promise<{ code: number; stdout: string; stderr: string }> {
  const proc = Bun.spawn(cmd, { stdout: "pipe", stderr: "pipe", env: process.env });
  let killedBecause: string | undefined;
  const killAfter = (ms: number, reason: string) =>
    setTimeout(() => {
      killedBecause ??= `${cmd[0]} ${reason} ${ms} ms`;
      proc.kill("SIGKILL");
    }, ms);
  const ceiling = killAfter(ceilingMs, "timed out after");
  const armIdle = () =>
    idleMs === undefined ? undefined : killAfter(idleMs, "made no progress for");
  let idle = armIdle();
  const onProgress = watchProgress(() => {
    clearTimeout(idle);
    idle = armIdle();
  });
  try {
    const [stdout, stderr, code] = await Promise.all([
      drain(proc.stdout, idleMs === undefined ? undefined : onProgress),
      drain(proc.stderr),
      proc.exited,
    ]);
    if (killedBecause) throw new Error(killedBecause);
    return { code, stdout, stderr };
  } finally {
    clearTimeout(ceiling);
    clearTimeout(idle);
  }
}

/** Sets `attr` to how long `work` took, also when it throws: a killed run shows its time in the trace. */
async function timed<T>(span: Span, attr: string, work: () => Promise<T>): Promise<T> {
  const started = performance.now();
  try {
    return await work();
  } finally {
    span.setAttributes({ [attr]: Math.round(performance.now() - started) });
  }
}

function failure(tool: string, stderr: string, code: number): Error {
  return new Error(`${tool} exited with ${code}: ${stderr.trim().slice(-STDERR_TAIL)}`);
}

/** Single quotes are the only character the concat demuxer's quoted paths need escaped. */
const concatLine = (path: string) => `file '${path.replaceAll("'", "'\\''")}'`;

/**
 * Joins the segments with ffmpeg's concat demuxer and re-encodes them as mono 16 kHz AAC in
 * m4a, the shape the transcription model wants. Works in a fresh temp dir that is always removed.
 */
export const ffmpegConcat: ConcatFn = (paths, opts) =>
  withSpan("audio.concat", { segments: paths.length }, (span) => concatSegments(paths, opts, span));

async function concatSegments(
  paths: string[],
  opts: ConcatOptions | undefined,
  span: Span,
): Promise<{ bytes: Uint8Array; seconds: number }> {
  if (paths.length === 0) throw new Error("concat: no segments given");
  let inputBytes = 0;
  for (const path of paths) {
    const file = Bun.file(path);
    if (!(await file.exists())) throw new Error(`concat: segment file missing: ${path}`);
    inputBytes += file.size;
  }
  span.setAttributes({ input_bytes: inputBytes });

  const dir = await mkdtemp(join(tmpdir(), "iris-concat-"));
  try {
    const list = join(dir, "list.txt");
    const out = join(dir, "memo.m4a");
    await writeFile(list, `${paths.map(concatLine).join("\n")}\n`);

    // The split tells a slow concat apart in the trace: a cold or contended ffmpeg, a slow probe, or the read-back.
    const ffmpeg = await timed(span, "ffmpeg_ms", () =>
      run(
        [
          "ffmpeg",
          "-hide_banner",
          "-loglevel",
          "error",
          "-nostats",
          "-progress",
          "pipe:1",
          "-y",
          "-f",
          "concat",
          "-safe",
          "0",
          "-i",
          list,
          "-vn",
          "-ac",
          "1",
          "-ar",
          "16000",
          "-c:a",
          "aac",
          "-b:a",
          "32k",
          "-movflags",
          "+faststart",
          out,
        ],
        {
          idleMs: opts?.idleMs ?? FFMPEG_IDLE_MS,
          ceilingMs: opts?.ceilingMs ?? FFMPEG_CEILING_MS,
        },
      ),
    );
    if (ffmpeg.code !== 0) throw failure("ffmpeg", ffmpeg.stderr, ffmpeg.code);

    const probe = await timed(span, "ffprobe_ms", () =>
      run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", out], {
        ceilingMs: FFPROBE_TIMEOUT_MS,
      }),
    );
    if (probe.code !== 0) throw failure("ffprobe", probe.stderr, probe.code);
    const seconds = Number.parseFloat(probe.stdout.trim());
    if (!Number.isFinite(seconds)) {
      throw new Error(`ffprobe returned no duration: ${probe.stdout.trim().slice(0, 100)}`);
    }

    const bytes = new Uint8Array(await Bun.file(out).arrayBuffer());
    span.setAttributes({ output_bytes: bytes.byteLength, audio_seconds: seconds });
    return { bytes, seconds };
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

/** The scrubber serves the same mono 16 kHz m4a the transcriber receives. */
export const ffmpegCombiner: AudioCombiner = {
  async combine(paths) {
    return (await ffmpegConcat(paths)).bytes;
  },
};

/**
 * `POST <audio door>/audio/transcriptions` (multipart, OpenAI-compatible) with `Authorization: Bearer`.
 * Every answer carries `agw-run-id`, the agent-workflows run that records the call and its cost; it is
 * stamped on the span and the log lines in place of the old `x-audio-source` attribution.
 */
export function createAudioDoorTranscriber(opts: AudioDoorTranscriberOptions): Transcriber {
  const concat = opts.concat ?? ffmpegConcat;
  const timeoutMs = opts.timeoutMs ?? TIMEOUT_MS;
  // The hang guard fired: the step fails after this one window, it is not retried (`hangGuardFailure`).
  const hungOr = (err: unknown, otherwise: (err: unknown) => unknown): unknown =>
    err instanceof Error && err.name === "TimeoutError"
      ? hangGuardFailure(`audio door transcription timed out after ${timeoutMs} ms`, {
          cause: err,
        })
      : otherwise(err);

  const unreadable = (err: unknown): Error => {
    const classified = fetchFailure(err);
    if (classified instanceof TransientError) return classified;
    const reason = err instanceof Error ? err.message : String(err);
    return new Error(`audio door transcription response is unreadable: ${reason}`, {
      cause: err,
    });
  };

  return {
    async transcribe({ memoId, segmentPaths, language }): Promise<TranscriptionResult> {
      const { bytes, seconds } = await concat(segmentPaths);

      const form = new FormData();
      form.append("file", new Blob([bytes], { type: "audio/mp4" }), "memo.m4a");
      form.append("model", MODEL);
      form.append("response_format", "json");
      if (language) form.append("language", language);

      return withSpan(
        "audio_door.transcribe",
        { memo_id: memoId, downstream: "audio-door" },
        async (span) => {
          const { res, runId } = await opts.client
            .post({ path: "/audio/transcriptions", body: form, timeoutMs })
            .catch((err: unknown) => {
              throw hungOr(err, fetchFailure);
            });
          span.setAttributes({ status: res.status, [RUN_ID_ATTR]: runId });
          if (!res.ok) {
            // The guard also covers this read: a 5xx whose body stalls is the same hang, not a transient failure.
            const body = (
              await res.text().catch((err: unknown) => {
                if (err instanceof Error && err.name === "TimeoutError") {
                  throw hungOr(err, (e) => e);
                }
                return "";
              })
            ).slice(0, BODY_MAX);
            // The step error is stored and served, and the body may echo the audio's text: the log gets its length only.
            log("audio_door.error_body", {
              memo_id: memoId,
              [RUN_ID_ATTR]: runId,
              status: res.status,
              body_chars: body.length,
            });
            const kind = res.status === 413 ? " (413 is terminal: the audio is too large)" : "";
            throw httpFailure(
              `audio door transcription failed: ${res.status}${kind}${runId ? ` (run ${runId})` : ""}`,
              res.status,
            );
          }

          const parsed = TranscriptionResponse.safeParse(
            await res.json().catch((err: unknown) => {
              // The window also covers the body: a timeout while it streams is the same hang. A lost
              // connection is as transient as one on the request; anything else (a 200 that is not
              // JSON) is a final failure that names itself.
              throw hungOr(err, unreadable);
            }),
          );
          if (!parsed.success) {
            throw new Error("audio door transcription response has no text field");
          }
          // The door's answer carries no cost (agent-workflows books it under `agw-run-id`): an estimate from the audio's length.
          const costUsd = estimateTranscribeCostUsd(seconds);
          span.setAttributes({ cost_usd: costUsd, cost_estimated: true });
          log("audio_door.transcribed", {
            memo_id: memoId,
            [RUN_ID_ATTR]: runId,
            audio_seconds: seconds,
            text_chars: parsed.data.text.length,
            cost_usd: costUsd,
          });
          return {
            text: parsed.data.text,
            audioSeconds: seconds,
            costUsd,
            costEstimated: true,
            recording: bytes,
          };
        },
      );
    },
  };
}
