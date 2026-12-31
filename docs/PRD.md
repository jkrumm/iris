# Iris — Product Requirements

Status: v1.2, 2026-11-04 (direction "Hermes decides" added; round-1 mockup feedback folded in 2026-10-27). Owner: Johannes Krumm (the only user). Companion:
[`TDD.md`](TDD.md) holds how it is built.

## TLDR

Iris is my voice channel into the agent estate. I press the Lock Screen control,
talk for anywhere from ten seconds to forty minutes, and the memo lands where it
belongs: a journal entry in the brain, a prompt into a running herdr tab, or a
Hermes request. One sharp line on the Lock Screen then tells me what happened,
and a button plays the answer. I rarely open the app. When I do, it shows the
history and the Hermes threads, and I can continue any of them by voice. The
MacBook gets the same flow from the menu bar. Later, Iris becomes where agents
reach me, replacing Slack `#agents`.

## Direction 2026-11-04 (owner): Hermes decides, Iris gets simpler

Supersedes the R2 routing requirements below wherever they conflict. After two weeks of test cycles the owner wants Iris to be the thing he
actually uses: simple, stable, a clean front-end for one Hermes agent.

- **Routing moves to Hermes.** Iris no longer classifies a memo. Every memo except a plain transcription goes to Hermes, and Hermes decides
  what it is and does it with its skills: an answer or a chat, a captured task or GitHub issue, a note in the brain, a prompt into a
  Herdr tab. Evidence: 16 of 27 `auto` memos in production parked at `needs_route` on low `decide` confidence (0.25-0.77). Iris drops
  `decide`, `needs_route`, spoken prefixes, the journal and herdr destinations and the route answer UI.
- **Two modes, three visible buttons:** a large Hermes button (robot, the default), a smaller Transcribe button (text only, no agent) and a
  Text button. No hidden long-press mode choice.
- **Hermes reports back in a structured way:** a short free-form kind (dynamic categories instead of a fixed route list) and a headline,
  plus the tools it used. The summary and the spoken line stay with agw `triage` over transcript + final reply only. Hermes also hands
  agent work to the software factory, not only to Herdr tabs. Iris shows these; Hermes' prompts and skills get better over time on the Hermes side.
- **Less chrome:** no title block on top of the screens (the tab bar says where you are); the step waterfall moves to a collapsed Details
  section at the end of the memo. Stats stay.
- **The paid Apple team is live:** APNs (alerts, Live Activity push), App Groups (widgets), and updates without admin rights on both devices:
  TestFlight on the iPhone, Developer ID + Sparkle on the Mac (`research/2026-11-04-apple-paid-team.md`). Internal for now; a public future
  stays open, so nothing ties Iris to this estate's hostnames.

## Problem

The tools I use today each fail differently:

| Today | Fails because |
|-|-|
| iOS keyboard dictation | Short-lived, dies when I switch apps, no routing |
| Slack voice memo in `#inbox` | Slow to start, Slack is the wrong home, Hermes answers aloud in public |
| Hermes Desktop | Clunky, Mac only, 120 s recording cap |
| Hermes on mobile | Doesn't exist in a usable form |
| Any recorder in the car | Records the car's poor microphone; switching inputs is buried in iOS |

There is no single place where a thought becomes an action and I can see what
the action was.

## Principles

- **Capture first.** Starting a memo takes one press and works from the Lock
  Screen. Audio is never lost: at most 10 s on a crash, and nothing when there
  is no network.
- **Never open the app to finish a flow.** The Live Activity and the
  notifications carry status, result, actions and playback.
- **Silent by default.** The result is text. Audio plays only when I ask for it
  or when spoken replies are on. In public, nothing talks.
- **Sharp, not chatty.** A result is one line plus an optional short detail.
  No paragraphs on the Lock Screen.
- **Visible and debuggable.** Every memo shows its steps, timing, cost and any
  error, and can be retried from any step.
- **Mine.** It is built for one user, German and English, on my estate. No
  onboarding, accounts or multi-tenancy.

## Use cases

| ID | Situation | Flow |
|-|-|-|
| U1 | Walking, a thought for the journal | Lock Screen control → "Journal, …" → lock the phone → done card: "Journal · 2 min · <title>" |
| U2 | In the car, an instruction for a running agent | Control → the mic is automatically the iPhone's, not the car's → "Tab dotfiles, …" → "→ dotfiles · factory-w1a" |
| U3 | A question for Hermes | Control → talk → the done card shows the condensed answer → [Play] reads it aloud |
| U4 | A 40-minute brain dump while switching apps | The take survives app switches, the Lock Screen and a phone call (pause and resume); segments upload while I talk |
| U5 | Continue a Hermes thread | Iris → thread → hold-to-talk → the reply appears in place, plus a notification if I left |
| U6 | At the MacBook | Hotkey → floating panel → talk → native notification |
| U8 | A question I want answered, nothing to file | Hermes → talk → a rendered answer in a thread, spoken on demand |
| U9 | Can't talk (meeting, train) | Type the memo instead; it goes through the same routing |
| U7 | An agent needs me | A rich notification with the question → tap an option, type or [Reply by voice] → the agent reads the answer from its ask |

## Requirements

**Capture (iOS)**
- **R-CAP-1:** A recording starts from a Lock Screen control in the system slots,
  and also from Control Center, Siri and Spotlight ("Record with Iris",
  "Transcribe with Iris"). Briefly bringing the app to the foreground at the
  start is acceptable. The phrases are registered; only a device can prove that
  Siri understands them and that a start works on a locked phone.
- **R-CAP-2:** The recording continues while the phone is locked, in other apps
  and during calls (paused, then resumed). There is no duration cap below 2 h.
- **R-CAP-3:** The mic can be switched mid-take from the Live Activity and from
  the app. The current input is always visible.
- **R-CAP-4:** Per-route mic preferences ("car → built-in mic"), local to each
  device, applied at start.
- **R-CAP-5:** Audio is persisted in 10 s segments that upload while recording.
  A crash loses at most one segment, and an offline take uploads later on its
  own.
- **R-CAP-6:** The mode is chosen at capture: Hermes (default) or Transcribe
  (text only, no agent).
- **R-CAP-7:** A typed memo is the fallback when speaking isn't possible. It
  takes the same modes and the same pipeline, without STT.

- **R-CAP-8:** A question can be asked in words from Siri and Shortcuts ("Ask
  Iris"). A short answer comes back as text within 20 s, a later one as the usual
  notification. A conversation opens by its title. Both need an unlocked phone.

**Results**
- **R-RES-1:** The Live Activity progresses recording → uploading → processing →
  done, with a result line, and updates remotely after the app is suspended.
- **R-RES-2:** A memo without a Live Activity ends in a notification with its
  kind and headline (never the reply) and the actions [Reply] [Reply by voice]
  [Play]; each opens the app.
- **R-RES-3:** [Play] on the Live Activity speaks the reply (TTS) without opening
  the app (not yet proven on a device). Spoken-replies mode plays automatically.

**Routing**
- **R-RTE-1:** Every memo except a transcription goes to Hermes unchanged; Hermes
  decides what it is and acts (Direction 2026-11-04). Iris routes nothing itself.

**History and threads**
- **R-HIS-1:** History lists each conversation with its kind, state, one line and
  time, newest first, with a switch for Chats, Transcripts and All. It is
  searchable by transcript, filterable by kind and state.
- **R-HIS-2:** Memo detail shows the transcript, a scrubbable player with 10 s
  back, [Play reply] and errors with [Retry from step]. The step waterfall (each
  step starting where the previous ended, compared with that step's usual
  duration) and the cost are in Details, opened from the toolbar (a sheet on the iPhone, a
  popover on the Mac), with the memo id, which without dashes is the trace id.
- **R-HIS-4:** A stats view shows what I record and route, how often, and
  trends over days and weeks.
- **R-HIS-3:** The Hermes thread view shows the session transcript, rendered as
  markdown, with hold-to-talk appending to that session.

**Mac**
- **R-MAC-1:** A menu-bar app with a global hotkey (distinct from my existing
  input-box dictation key) and a floating panel showing the timer, level meter
  and mic picker.
- **R-MAC-2:** The same modes, history and notifications as iOS (including
  Reply). Mic preferences are its own.

**Operability**
- **R-OPS-1:** One trace per memo, from the phone through the server to every
  downstream call, viewable in HyperDX.
- **R-OPS-2:** The cost per memo (STT, routing, summary, TTS) is visible in the
  memo detail and attributed to Iris in the estate's usage data.
- **R-OPS-3:** The app can be built, run, screenshotted and tested by agents on
  the mini without me, except for one-time device pairing.

## Non-functional

| Concern | Target |
|-|-|
| Start latency | Control press → recording in < 1.5 s |
| Audio loss | ≤ 10 s on a crash, 0 when offline (an outbox) |
| Result latency | A 2-min journal memo: done card < 20 s after [Stop]; Hermes: STT + Hermes time + < 5 s |
| Privacy | Tailnet only; audio deleted once transcribed (a failed memo keeps it 7 days for a retry); a conversation (transcripts and replies) is deleted 30 days after its last memo, unless it is a favorite |
| Cost | Visible per memo; no hidden model calls |
| Availability | Capture works with the server down (queued); results need the mini |

## Non-goals

- No App Store release, no other users, no accounts.
- ~~No full chat client~~ (reversed by the owner 2026-11-10): every Hermes memo
  is a conversation on the phone and the Mac, with an inline reply bar (type,
  hold to talk, locked recording) from the first turn. Argo's Hermes chat stays
  the rich web surface for everything beyond a conversation with Iris (session
  management, tools, settings).
- No replacement for Collie: Iris sends into a tab but does not drive one.
- No on-device-only transcription as the source of truth (live preview only,
  later).
- Android, Watch and CarPlay are out of scope for now.

## Release plan

Shipped: R0 server, R1 capture, R2 routing (replaced by Hermes, 2026-11-04), R3 history, R4 Mac, R5 polish (live preview, spoken replies; widgets dropped, owner 2026-11-06), R6 agent inbox.

## Later (after R5, not scheduled)

- **Claude subscription status and token usage** (the Max accounts' 5-hour and 7-day windows; usage-tracker / Argo data).
- **A herdr / agent fleet overview:** running agents and their state, like the owner's Hermes fleet-status skill.

These get their own screens and their own design round.

## Success

- **Adoption:** after R2, Iris carries ≥ 90 % of my spoken input (Slack voice
  memos go to zero).
- **Reliability:** zero lost takes; every failed memo is visible and
  retryable.
- **Polish:** I don't open the app for U1–U3.

## Open questions

- **Journal home:** a brain decision, still open. Until then Hermes answers a
  journal thought and files nothing.
