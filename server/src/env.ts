import { z } from "zod";
import { parsePresets } from "./memo/presets.js";
import { parseToolLabels } from "./memo/step-label.js";

const emptyToUndefined = (v: unknown) => (v === "" ? undefined : v);

const LOOPBACK_HOST = /^(localhost|127(\.\d{1,3}){3}|\[::1\])$/;

const httpsOrLoopback = (v: string) => {
  // zod runs the refinement after a failed `url()` too.
  if (!URL.canParse(v)) return false;
  const { protocol, hostname } = new URL(v);
  return protocol === "https:" || (protocol === "http:" && LOOPBACK_HOST.test(hostname));
};

/** The bearer travels with every call, so a downstream is reached over TLS or on this machine only. */
const bearerUrl = (name: string) =>
  z
    .url()
    .refine(
      httpsOrLoopback,
      `${name} must be https or a loopback host (127.0.0.1, localhost, [::1]): the bearer token is sent with every request`,
    );

export const Env = z.object({
  PORT: z.coerce.number().default(7730),
  // The mini pins 127.0.0.1 so only Caddy fronts it, never the LAN or a raw tailnet port.
  HOST: z.string().default("127.0.0.1"),
  // Audio segments and the SQLite file live here (`~/.iris/data` on the mini).
  IRIS_DATA: z.string().default("./data"),
  // Per-segment upload cap; a 10 s m4a segment is well under 1 MB.
  IRIS_MAX_SEGMENT_BYTES: z.coerce.number().int().positive().default(5_000_000),
  // `token=device,token=device` — see `parseDeviceTokens`: a token needs 32 characters, a bad entry fails the boot.
  // Empty means every /v1/* call is 401.
  IRIS_DEVICE_TOKENS: z.string().default(""),
  // Downstream adapters. Each is optional: unset leaves its step without a handler (memos wait)
  // and shows up in /health `degraded`.
  // The agent-workflows audio door (STT + TTS): base with the version segment, `http://127.0.0.1:7792/v1` on the
  // mini, and the caller token (`iris=` line of `~/.agent-workflows/data/door-tokens`, read by `launch.sh`). Both are
  // required for `transcribe` and `speech` to register.
  AUDIO_DOOR_URL: z.preprocess(emptyToUndefined, bearerUrl("AUDIO_DOOR_URL").optional()),
  AUDIO_DOOR_TOKEN: z.preprocess(emptyToUndefined, z.string().optional()),
  // `argo`: a live call starts with today's and tomorrow's appointments, read through the `argo` CLI on the PATH.
  IRIS_AGENDA: z.preprocess(emptyToUndefined, z.enum(["argo"]).optional()),
  // Smoke runs only: the door replays recorded live events instead of calling the provider (`x-agw-live-loopback`), so a call costs nothing.
  AUDIO_DOOR_LIVE_LOOPBACK: z.preprocess(emptyToUndefined, z.stringbool().default(false)),
  // The agent-workflows host (`triage`, the summarize step): `http://127.0.0.1:7791` on the mini, and its bearer
  // (`op://mini/agent-workflows/API_SECRET`). Both are required for it to register.
  AGW_URL: z.preprocess(emptyToUndefined, bearerUrl("AGW_URL").optional()),
  AGW_API_SECRET: z.preprocess(emptyToUndefined, z.string().trim().optional()),
  // The Hermes API server and its key: the one destination, where every memo but a `transcribe` one goes. Both are required for `act` to register.
  HERMES_URL: z.preprocess(emptyToUndefined, z.url().optional()),
  HERMES_TOKEN: z.preprocess(emptyToUndefined, z.string().optional()),
  // Whether a voice call is offered and started: `on` or `off` (the default; `.env.mini.tpl` turns it on), so no app without a
  // voice provider draws a call button that can only fail. `GET /v1/capabilities` tells the apps, and `POST /v1/calls` is 503 while off.
  IRIS_CALLS: z.preprocess(emptyToUndefined, z.enum(["on", "off"]).default("off")),
  // The voice of a live call, one of the provider's voice names, sent at every session create.
  IRIS_CALL_VOICE: z.preprocess(emptyToUndefined, z.string().default("flitz")),
  // The software factory's read of an artifact (`iris-doc artifact=<id>`): its server on this machine (`http://127.0.0.1:7793`), its
  // read token (`op://mini/software-factory/FACTORY_READ_TOKEN`) and the Console's base for the "Open in the Console" link. All three
  // are required for the `factory` port to register.
  FACTORY_URL: z.preprocess(emptyToUndefined, bearerUrl("FACTORY_URL").optional()),
  FACTORY_READ_TOKEN: z.preprocess(emptyToUndefined, z.string().trim().optional()),
  // Iris's caller token at the factory (`op://mini/software-factory/FACTORY_IRIS_CALLER_TOKEN`): with `FACTORY_URL` it registers the
  // `factory-chat` port, so a memo can name a factory chat as its receiver.
  FACTORY_CALLER_TOKEN: z.preprocess(emptyToUndefined, z.string().trim().optional()),
  FACTORY_CONSOLE_URL: z.preprocess(
    emptyToUndefined,
    z
      .url()
      .refine(
        httpsOrLoopback,
        "FACTORY_CONSOLE_URL must be https or a loopback host (127.0.0.1, localhost, [::1])",
      )
      .optional(),
  ),
  // Model presets (`memo/presets.ts`): JSON, 1 to 5 of {id, label, detail, provider?, model?, effort?, default?}, exactly one default.
  // Unset: no presets, `GET /v1/presets` is empty and Hermes gets no model request. A bad value fails the boot.
  IRIS_MODEL_PRESETS: z
    .preprocess(emptyToUndefined, z.string().optional())
    .transform((raw, ctx) => {
      try {
        return parsePresets(raw);
      } catch (err) {
        ctx.addIssue({ code: "custom", message: err instanceof Error ? err.message : String(err) });
        return z.NEVER;
      }
    }),
  // Plain words for known tool calls (`memo/step-label.ts`, `memo.activity`): JSON of {tool, match?, title}, first match wins; `match` is a
  // word-wise prefix of a terminal command's program and subcommands, a query or a host. Unset: every step is titled by the rules alone.
  // A bad value fails the boot. The mini's entries are in `~/.config/iris/tool-labels.json`, which scripts/launch.sh reads (real tool
  // names stay out of this public repo).
  IRIS_TOOL_LABELS: z.preprocess(emptyToUndefined, z.string().optional()).transform((raw, ctx) => {
    try {
      return parseToolLabels(raw);
    } catch (err) {
      ctx.addIssue({ code: "custom", message: err instanceof Error ? err.message : String(err) });
      return z.NEVER;
    }
  }),
  // APNs credentials. The APNs notifier needs all four (else the log notifier runs, which is not
  // `degraded`). `APNS_KEY_P8` is the .p8 PEM, literal `\n` escapes allowed; `APNS_TOPIC` the bundle id.
  APNS_KEY_P8: z.preprocess(emptyToUndefined, z.string().optional()),
  APNS_KEY_ID: z.preprocess(emptyToUndefined, z.string().optional()),
  APNS_TEAM_ID: z.preprocess(emptyToUndefined, z.string().optional()),
  APNS_TOPIC: z.preprocess(emptyToUndefined, z.string().optional()),
  // Boots every downstream port from in-memory fakes (`make e2e`). Never set in production;
  // scripts/launch.sh refuses to start with it. Empty = off.
  IRIS_FAKES: z.preprocess(emptyToUndefined, z.stringbool().default(false)),
  NODE_ENV: z.enum(["development", "test", "production"]).default("development"),
  // The full git sha of the running checkout (scripts/launch.sh exports it at start): /health answers it as `version`, and the
  // server's records carry its first seven characters as `service.version`. Required in production once an endpoint is set.
  GIT_SHA: z.preprocess(emptyToUndefined, z.string().optional()),
  // `host.name` of the server's records (.env.mini.tpl); empty leaves it unset.
  IRIS_HOST_NAME: z.string().default(""),
  // Optional with no default: unset keeps local dev and every test console-only.
  OTEL_EXPORTER_OTLP_ENDPOINT: z.preprocess((v) => (v === "" ? undefined : v), z.url().optional()),
  OTEL_SERVICE_NAME: z.string().default("iris-server"),
  OTEL_EXPORTER_OTLP_HEADERS: z.string().default(""),
  OTEL_EXPORTER_OTLP_AUTHORIZATION: z
    .string()
    .optional()
    .transform((v) => (v ? v : undefined)),
  OTEL_EXPORTER_OTLP_AUTH_SCHEME: z.string().default(""),
});

export const env = Env.parse(process.env);
