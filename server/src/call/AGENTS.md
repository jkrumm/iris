# server/src/call/ (live voice calls)

Behaviour and routes: `docs/http-api.md` **Calls**; the module map: `docs/server-design.md`. The audio door's live routes and caps: agent-workflows `docs/audio-door.md`.

- The voice model speaks and Hermes works: a task and every fact about the owner's things go to Hermes as an ordinary memo of the call's conversation (`MemoService.createTextMemo`, never a second delivery path), so artifacts, push, retention and search come with it. A call-only fact goes through `CallTurns`, not into `MemoMode`: a new wire mode would break shipped apps that decode it.
- The event shapes are agent-workflows `docs/audio-door.md` "Status". A delegation names no task and may arrive before the question's last words: the task is read once the caller's transcript is quiet. Send progress as `session.thinking.append` only: a tool step sent as `session.commentary.append` made the voice model invent the result. `make smoke-call LIVE=1` checks a change to the instructions or the events against a real session (paid).
- The live transcript often leaves the final `?` off a whole question, so punctuation alone never says a sentence is unfinished (`unfinished` in `call.ts`).
- One call at a time per server, ended on every path (hang-up, the door's caps, a lost sideband, drain, boot recovery) through `finish`, which is idempotent. `/health` `inflight` counts a live call.
- A pin answers at once only while fresh (`CARD_FRESH_MS`, 20 minutes, `call.ts`): the rule is the instructions' line and `cardsRefresh`. Change either with `make smoke-call LIVE=1`.
- Never log speech, a task, a reply or a progress line; ids, counts, reasons and seconds only. The pins in a call's instructions are at most 6 KB.
- `argo` gets `ARGO_TOKEN` from its caller's environment (the server: `.env.mini.tpl`; Hermes' terminal holds one). Without it each read renders a secrets template: seconds under load, past the call's 3 s budget, and 4 to 11 s in Hermes. A shell timing does not show it; check the server's `call.agenda_unread` log.
- `start` sends `Destination.warmUp` (a throwaway Hermes turn, never awaited). `call.warmed_up` `ms` against the first task's time tells whether the task came after it.
- A call's tests run against `fakeLiveDoor` and a Hermes whose turns the test releases (`service.test.ts`); `make e2e` runs a whole scripted call, `make smoke-call` one through the real door's loopback replay, `LIVE=1` through a real session.
