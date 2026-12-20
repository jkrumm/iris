# server/src/call/ (live voice calls)

Behaviour and routes: `docs/http-api.md` **Calls**; the module map: `docs/server-design.md`. The audio door's live routes and caps: agent-workflows `docs/audio-door.md`.

- The voice model speaks and Hermes works: a task and every fact about the owner's things go to Hermes as an ordinary memo of the call's conversation (`MemoService.createTextMemo`, never a second delivery path), so artifacts, push, retention and search come with it. A call-only fact goes through `CallTurns`, not into `MemoMode`: a new wire mode would break shipped apps that decode it.
- The provider's events are not captured anywhere: the shapes in `service.ts` come from its reference pages (a delegation event names no task; progress is `session.thinking.append`, a result `session.commentary.append`, both with the delegation id). Check them against the first real session; the door cannot open one while IU refuses the Live API.
- One call at a time per server, ended on every path (hang-up, the door's caps, a lost sideband, drain, boot recovery) through `finish`, which is idempotent. `/health` `inflight` counts a live call.
- Never log speech, a task, a reply or a progress line; ids, counts, reasons and seconds only. The pins in a call's instructions are at most 6 KB.
- A call's tests run against `fakeLiveDoor` and a Hermes whose turns the test releases (`service.test.ts`); `make e2e` runs a whole scripted call, `make smoke-call` one through the real door's loopback replay.
