import { z } from "zod";
import {
  LiveDoorError,
  type LiveClosed,
  type LiveDoor,
  type LiveEvent,
  type LiveSession,
  type Sideband,
  type SidebandHandlers,
} from "../ports/live.js";
import { log } from "../telemetry/log.js";
import { withSpan } from "../telemetry/trace.js";
import { RUN_ID_ATTR, type AudioDoorClient } from "./audio-door-client.js";

// A hang guard, not a budget: a WebRTC create waits for the provider's answer.
const CREATE_TIMEOUT_MS = 30_000;
// The door waits up to 5 s for the provider's final usage before it answers a close.
const CLOSE_TIMEOUT_MS = 15_000;
const OPEN_TIMEOUT_MS = 10_000;
const BODY_MAX = 300;
/** How soon the voice takes a pause for the end of a turn: `low` leaves the caller time to think in the middle of a sentence. */
const SPEECH_EAGERNESS = "low";
/** The provider announces a delegation after this long, unless the empty thinking append has cancelled it: 800 is its maximum. */
const ACK_DELAY_MS = 800;

/** The header that makes the door replay recorded events instead of calling the provider (no spend, no provider). */
const LOOPBACK_HEADER = "x-agw-live-loopback";

const Created = z.object({
  id: z.string().min(1),
  transport: z.object({ type: z.string(), sdp: z.string().optional() }).optional(),
  limits: z.object({ max_seconds: z.number(), idle_seconds: z.number() }),
  attach_url: z.string().optional(),
  run_id: z.string().optional(),
});

const Closed = z.object({
  reason: z.string(),
  usage: z.object({ seconds: z.number() }).partial().optional(),
  cost_usd: z.number().nullish(),
});

const DoorError = z.object({ error: z.object({ code: z.string().optional() }).partial() });

async function failureOf(res: Response, what: string): Promise<LiveDoorError> {
  const text = (await res.text().catch(() => "")).slice(0, BODY_MAX);
  let code: string | undefined;
  try {
    code = DoorError.parse(JSON.parse(text)).error.code;
  } catch {
    // not the door's envelope
  }
  // The body may echo the caller's input: the message names the status and the door's code only.
  const detail = `${what} failed: ${res.status}${code ? ` ${code}` : ""}`;
  if (res.status === 409) return new LiveDoorError("busy", detail);
  if (res.status === 502 && code === "live_sideband_unavailable") {
    return new LiveDoorError("sideband", detail);
  }
  if (res.status >= 400 && res.status < 500) return new LiveDoorError("rejected", detail);
  return new LiveDoorError("unavailable", detail);
}

const unreachable = (what: string, err: unknown) =>
  new LiveDoorError(
    "unavailable",
    `${what} failed: ${err instanceof Error ? err.message : String(err)}`,
    {
      cause: err,
    },
  );

/**
 * The live routes of the agent-workflows audio door: `POST /live/sessions` creates, `GET …/attach` is the WebSocket of the sideband and
 * `POST …/close` ends the session and answers its record. `loopback` asks the door to replay recorded events (smoke runs).
 */
export function createAudioDoorLive(opts: {
  client: AudioDoorClient;
  /** The voice of every call (`IRIS_CALL_VOICE`). */
  voice: string;
  loopback?: boolean;
}): LiveDoor {
  const { client, voice, loopback = false } = opts;

  return {
    create({ transport, instructions }) {
      return withSpan(
        "live_door.create",
        { downstream: "audio-door", transport: transport.type },
        async (span) => {
          const body = JSON.stringify({
            transport,
            instructions,
            delegation: { type: "client", acknowledgement_delay_ms: ACK_DELAY_MS },
            voice,
            speech_eagerness: SPEECH_EAGERNESS,
          });
          const { res, runId } = await client
            .post({
              path: "/live/sessions",
              body,
              headers: {
                "content-type": "application/json",
                ...(loopback && { [LOOPBACK_HEADER]: "1" }),
              },
              timeoutMs: CREATE_TIMEOUT_MS,
            })
            .catch((err: unknown) => {
              throw unreachable("live session create", err);
            });
          span.setAttributes({ status: res.status, [RUN_ID_ATTR]: runId });
          if (!res.ok) throw await failureOf(res, "live session create");
          const parsed = Created.safeParse(await res.json().catch(() => null));
          if (!parsed.success) {
            throw new LiveDoorError(
              "unavailable",
              "live session create answered an unreadable body",
            );
          }
          const { id, transport: answer, limits, attach_url } = parsed.data;
          log("live_door.created", {
            [RUN_ID_ATTR]: runId,
            transport: transport.type,
            voice,
            loopback,
          });
          return {
            id,
            answer: answer?.sdp ?? null,
            maxSeconds: limits.max_seconds,
            idleSeconds: limits.idle_seconds,
            attachPath: attach_url ?? null,
            runId: runId ?? parsed.data.run_id ?? null,
          } satisfies LiveSession;
        },
      );
    },

    attach(session, handlers: SidebandHandlers) {
      const path =
        session.attachPath ?? `/v1/live/sessions/${encodeURIComponent(session.id)}/attach`;
      return new Promise<Sideband>((resolve, reject) => {
        let opened = false;
        let ended = false;
        let socket: WebSocket;
        try {
          socket = client.connect(path);
        } catch (err) {
          reject(new LiveDoorError("sideband", "the sideband could not be opened", { cause: err }));
          return;
        }
        const timer = setTimeout(() => {
          if (opened) return;
          socket.close();
          reject(new LiveDoorError("sideband", "the sideband did not open in time"));
        }, OPEN_TIMEOUT_MS);
        const finish = () => {
          clearTimeout(timer);
          if (ended) return;
          ended = true;
          if (opened) handlers.onClose();
          else reject(new LiveDoorError("sideband", "the sideband closed before it opened"));
        };
        socket.addEventListener("open", () => {
          if (ended) return;
          opened = true;
          clearTimeout(timer);
          resolve({
            send: (event) => {
              if (!ended) socket.send(JSON.stringify(event));
            },
            close: () => socket.close(),
          });
        });
        socket.addEventListener("message", (message: MessageEvent) => {
          if (typeof message.data !== "string") return;
          let event: unknown;
          try {
            event = JSON.parse(message.data);
          } catch {
            return;
          }
          if (typeof event !== "object" || event === null || Array.isArray(event)) return;
          if (typeof (event as { type?: unknown }).type !== "string") return;
          handlers.onEvent(event as LiveEvent);
        });
        socket.addEventListener("close", finish);
        socket.addEventListener("error", finish);
      });
    },

    async close(id) {
      const { res, runId } = await client
        .post({
          path: `/live/sessions/${encodeURIComponent(id)}/close`,
          body: "{}",
          headers: { "content-type": "application/json" },
          timeoutMs: CLOSE_TIMEOUT_MS,
        })
        .catch((err: unknown) => {
          throw unreachable("live session close", err);
        });
      // A session the door no longer holds is closed already.
      if (res.status === 404)
        return { reason: "gone", seconds: null, costUsd: null } satisfies LiveClosed;
      if (!res.ok) throw await failureOf(res, "live session close");
      const parsed = Closed.safeParse(await res.json().catch(() => null));
      if (!parsed.success) {
        throw new LiveDoorError("unavailable", "live session close answered an unreadable body");
      }
      const { reason, usage, cost_usd } = parsed.data;
      log("live_door.closed", { [RUN_ID_ATTR]: runId, reason, seconds: usage?.seconds ?? null });
      return {
        reason,
        seconds: usage?.seconds ?? null,
        costUsd: cost_usd ?? null,
      } satisfies LiveClosed;
    },
  };
}
