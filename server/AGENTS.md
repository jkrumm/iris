# server/ (iris-server: Bun + Elysia + bun:sqlite)

Design is `docs/TDD.md` §3. The skill `iris-server` has the steps for a new pipeline step, adapter or route. Generic rules are dotfiles
`rules/typescript.md` and `rules/elysia.md` (chain methods for types; mount the auth guard with the `"plugin"` scope so it reaches sibling plugins). Elysia is the pin `basalt-server/versions.json` names: a verb method takes its options before the handler, `.get(path, { response }, handler)`.

## Structure and tests

- A downstream is a port in `src/ports/` with an in-memory fake in `ports/fakes.ts`; its adapter lives in `src/adapters/`. A new port is one entry in `src/compose.ts`, which is the only place a port is chosen (fake under `IRIS_FAKES=1`, real when its env is set, else absent and named in `degraded`), its fake in `fakePorts`, and its env var in `src/env.ts`.
- `src/app.ts` is pure composition (no env, no fs), `src/index.ts` wires the process, and `process.env` is read only in `src/env.ts` (`index.ts` also reads `GIT_SHA`).
- Tests are colocated `*.test.ts` with in-memory SQLite and injected fakes, HTTP through `app.handle(new Request())`. No `mock.module` or `spyOn`: they hide the port boundary. Run `make e2e` (needs ffmpeg) for anything on the pipeline.
- Migrations in `src/adapters/sqlite-migrations.ts` are append-only (`PRAGMA user_version`): add one, never edit one.
- `IRIS_FAKES=1` builds every port from fakes. Never set it in production; `scripts/launch.sh` refuses.
- The server is on `basalt-server` (read `node_modules/basalt-server/AGENTS.md`): `index.ts` boots and drains through its lifecycle, `startTelemetry` exports, `telemetry/trace.ts` and `log.ts` are the helpers, request spans are `requestSpan` of `basalt-server/elysia`, mounted first in `app.ts`, tests read records with `recorded` (`telemetry/test-support.ts`). `service.version` is `GIT_SHA`'s first seven characters (launch.sh exports the full sha, `/health` `version`). The client relay's OTLP JSON goes out through basalt-server's `createOtlpSender` (`adapters/otlp-forwarder.ts`), because the SDK cannot replay an app's ids and timestamps; its resource takes the same keys in `telemetry/relay.ts` (plus `host.name` for `iris-macos` only).
- Log through `telemetry/log.ts`, never `console.log`, and never a token, transcript or reply text.
- The agent-facing page (asks, pins, posts, pictures) is `docs/integrations.md`. `scripts/integrations.test.ts` runs its curl examples against a fake-booted server and checks every route and field it names against `contracts/`.

## Wire contract

- Every request and response shape is a pure TypeBox schema in `src/http/schemas.ts`, because it is the contract source. No Transform: Elysia's `t.Integer` is one, so integers are `t.Number({multipleOf: 1})` (`schemas.test.ts` fails otherwise; the two `t.Numeric` query params are the exception).
- A route or schema change means `make contracts`, updated `contracts/fixtures` (rules in `contracts/AGENTS.md`), a `manifest.json` entry, then `make check-contracts`.
- Elysia mutates the shared TypeBox objects when it composes routes (it adds `additionalProperties: false`), so `src/contracts/export.ts` strips that keyword to stay order-independent.
- Wire JSON is camelCase. Errors are `{error: <code>, message}` through the single `MemoError` mapping in `http/errors.ts`; routes and codes are in `docs/http-api.md`.
- `/v1/*` needs `Authorization: Bearer <token>`; `IRIS_DEVICE_TOKENS` is `token=device,token=device` (parsed and matched by `basalt-server/tokens`: a token of 32+ characters without whitespace, a unique device name of letters, digits, `-` and `_`; any other entry fails the boot) and empty means every call is 401; it also carries the agent callers of `POST /v1/notify` (entry `agent`). A device's identity is the name from the token map, never the request body.
- The guard answers 401 in `onTransform` (a throw, so a path no route matches stays 404); `derive` runs after validation, so it only hands `device` on. An `onParse` hook would void every `parse: "none"`, so `httpErrors` turns an unauthenticated parse failure, and a content type no parser reads (Elysia 2 throws a bare 415), into 401, and an authenticated one into 400. It answers 404 as the text `NOT_FOUND`, as Elysia 1 did. `autoHead()` keeps `HEAD` answering for every `GET`.
- `POST /v1/telemetry` reads and validates its own body (`parse: "none"`) so a bad token is 401 before any byte is read and an oversized body is cut at 256 KiB.
- SSE has no `Last-Event-ID` replay (clients refetch on reconnect). Long polls and SSE call `server.timeout(request, 0)` to escape Bun's idle timeout.

## Asks

- `src/ask/` is the generic Ask offering (a question an agent puts to the owner): it knows a question, its options and its answer, never a sender; no sender-specific field or branch goes in. Iris never calls a sender back: senders long-poll or list. Logs carry the ask id, state, caller and counts, never the question, context or answer. An ask of origin `reply` belongs to a memo and its conversation (a link, not a sender) and its answer is the next turn of that thread: `memo/reply-asks.ts`, `docs/TDD.md` §Reply asks. Routes and rules: `docs/http-api.md` **Asks**.

## Pins

- `src/pin/` is the generic Pin offering (a card any script keeps current under a key): it knows a title, a one-line summary and a show spec or document, never a sender; no sender-specific field or branch goes in. `PUT` takes `content` as any object (a union would report only its first branch) and `normalizePin` names the path of a fault; the exported contract keeps the strict `PutPinContract`. A put is told on its request span (`pin_key`, `pin_result`, `pin_bytes`), create and delete also in a log line; never a title, summary or content. Routes and rules: the `/pins` rows of `docs/http-api.md`.
- Posts (`src/post/`): a post is a memo with `from` set; filter `from === null` for the owner's turns.

## Uploaded images

- `src/media/` holds uploaded images (`POST /v1/uploads`): the server inlines `iris-image:<id>` references as `data:` URLs when a document, ask or pin is read, so the web views keep their no-network rule. Reads inline, writes echo the references; an image is deleted by `Images.sweep` (run by the purger) once no document names it, so a new place that stores document text must be added to `media/referrers.ts` (a memo's pictures are one). Limits and rules: `docs/http-api.md` **Images in documents**.

## Topics

- `src/topic/`: a conversation's topic is a memo column that the topic store writes on every memo of its thread; retention reads it. Rules: `docs/http-api.md` **Topics**.

## Pipeline

- Before changing anything under `src/memo/` or `src/pipeline/`, Read `src/memo/AGENTS.md`: the memo state machine, the store, the runner, the step handlers and the downstream rules.

## Telemetry

- Cost: a downstream's own cost is stored as reported; one it does not report (Hermes, STT) is estimated from `memo/pricing.ts`, the one price table, and marked `cost_estimated` / `usage.costEstimated`. A model with no rate is no cost plus a log line, never a guess. Span and log attributes carry no credential, transcript, reply text, path or device name, except `host.name` of `iris-macos` records (LLM token counts are fine).
- The trace id is the memo UUID without dashes; root span `memo`, a child per step. An export that fails is a log line, never an error to the client. An error `httpErrors` does not map answers Elysia's 500 and logs `http.error` with its class and route only.

## Where the detail is

- `docs/server-design.md`: module map, step results, Hermes decides, threads, `transcribe` mode, shutdown, audio door, agw host, speech and audio caches. Read it before changing the pipeline.
- `docs/server-replies-push.md`: Mermaid and artifact replies, APNs notify rules and transport, Live Activity payload, telemetry relay. Read it before changing `notify/`, `memo/reply-*.ts` or the relay.
- `docs/http-api.md`: every route with its status codes. Read it before changing `src/http/`.
