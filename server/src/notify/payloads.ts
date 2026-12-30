import type { Static } from "typebox";
import type { Ask } from "../ask/ask.js";
import type {
  AlertPayload,
  AskAlertPayload,
  AskClosedPayload,
  ContentState,
} from "../http/push-schemas.js";
import { HEADLINE_MAX, type Memo, type MemoState, type Summary } from "../memo/memo.js";
import type { ApnsMessage } from "../ports/apns.js";

// Pure payload builders: no clock, no network. The headline comes from the summary Hermes reported; without one, `notify` passes a
// transcript-derived one (pipeline/steps.ts), clipped to HEADLINE_MAX. Apple limits both an alert and a Live Activity
// push to 4 KB; every free-text field is capped far below that. The push shapes the Swift clients
// decode are the TypeBox schemas in `http/push-schemas.ts`.

export const MAX_PAYLOAD_BYTES = 4096;
/** How long an ended Live Activity stays on the Lock Screen. */
const DISMISS_AFTER_MS = 15 * 60 * 1000;

const ALERT_BODY_MAX = 200;
const NOTICE_TITLE_MAX = 100;
/** The APNs limit on `apns-collapse-id`. */
const COLLAPSE_ID_MAX_BYTES = 64;
const ROUTE_CHIP_MAX = 30;

export type LiveActivityPhase = LiveActivityContentState["phase"];
type LiveActivityContentState = Static<typeof ContentState>;
type AlertPayloadBody = Static<typeof AlertPayload>;
type AskAlertBody = Static<typeof AskAlertPayload>;
type AskClosedBody = Static<typeof AskClosedPayload>;

/** Cuts to `max` code points with an ellipsis, never splitting a surrogate pair. */
export function truncate(text: string, max: number): string {
  const points = Array.from(text);
  if (points.length <= max) return text;
  return `${points.slice(0, max - 1).join("")}…`;
}

/** `note` → `Note`: the chip and alert title for a memo's kind; null when Hermes reported none. */
export function kindChip(kind: string | null): string | null {
  if (!kind) return null;
  return truncate(kind.charAt(0).toUpperCase() + kind.slice(1), ROUTE_CHIP_MAX);
}

export function phaseOf(state: MemoState): LiveActivityPhase {
  switch (state) {
    case "notified":
      return "done";
    case "failed":
      return "failed";
    default:
      return "processing";
  }
}

function contentState(params: {
  memo: Memo;
  phase: LiveActivityPhase;
  headline: string | null;
}): LiveActivityContentState {
  const { memo, phase, headline } = params;
  const chip = kindChip(memo.kind);
  return {
    phase,
    ...(chip !== null && { routeChip: chip }),
    ...(headline !== null && { headline: truncate(headline, HEADLINE_MAX) }),
    hasReply: memo.replyText !== null && memo.replyText !== "",
  };
}

const epochSeconds = (at: Date) => Math.floor(at.getTime() / 1000);

/**
 * Priority 5 does not count toward the hourly Live Activity budget. `stepTitle` is the title of the tool step `act` is running (never
 * its detail, `memo/step-label.ts`): while the phase is `processing` it is the headline the island shows, else it is ignored.
 */
export function buildLiveActivityUpdate(params: {
  topic: string;
  memo: Memo;
  now: Date;
  stepTitle?: string;
}): ApnsMessage {
  const { topic, memo, now, stepTitle } = params;
  const phase = phaseOf(memo.state);
  return {
    headers: { topic: `${topic}.push-type.liveactivity`, pushType: "liveactivity", priority: 5 },
    payload: {
      aps: {
        timestamp: epochSeconds(now),
        event: "update",
        "content-state": contentState({
          memo,
          phase,
          headline:
            (phase === "processing" ? stepTitle : undefined) ?? memo.summary?.headline ?? null,
        }),
      },
    },
  };
}

/**
 * The announcement of a finished take: a final `update` (phase fixed to done, the memo is still `acted` when notify runs) that carries
 * the `alert` (kind chip or "Iris", the headline, the default sound). Apple documents the alert sound for `update`, not for `end`
 * (device D1-7: an `end` alert played none, docs/research/2026-11-07-live-activity-end-sound.md), so the sound rides this push; the
 * Lock Screen card lights up and there is no separate banner (TDD §3 notify). Apple puts `sound` inside the Live Activity `alert`.
 */
export function buildLiveActivityDone(params: {
  topic: string;
  memo: Memo;
  summary: Summary;
  now: Date;
}): ApnsMessage {
  const { topic, memo, summary, now } = params;
  return {
    headers: { topic: `${topic}.push-type.liveactivity`, pushType: "liveactivity", priority: 10 },
    payload: {
      aps: {
        timestamp: epochSeconds(now),
        event: "update",
        "content-state": contentState({ memo, phase: "done", headline: summary.headline }),
        alert: {
          title: kindChip(memo.kind) ?? "Iris",
          body: truncate(summary.headline, ALERT_BODY_MAX),
          sound: "default",
        },
      },
    },
  };
}

/**
 * The end, sent after `buildLiveActivityDone` and without an alert: the final state and `dismissal-date`. Its timestamp is one second
 * after `now` so the system, which shows the most recent timestamp, never treats it as older than the done update.
 */
export function buildLiveActivityEnd(params: {
  topic: string;
  memo: Memo;
  summary: Summary;
  now: Date;
}): ApnsMessage {
  const { topic, memo, summary, now } = params;
  return {
    headers: { topic: `${topic}.push-type.liveactivity`, pushType: "liveactivity", priority: 10 },
    payload: {
      aps: {
        timestamp: epochSeconds(now) + 1,
        event: "end",
        "dismissal-date": epochSeconds(new Date(now.getTime() + DISMISS_AFTER_MS)),
        "content-state": contentState({ memo, phase: "done", headline: summary.headline }),
      },
    },
  };
}

/**
 * Headline only, never transcript or reply text (TDD §12). The collapse id is the memo id (36
 * bytes, APNs allows 64), so a re-send after a partial notify failure replaces the banner.
 */
export function buildAlert(params: { topic: string; memo: Memo; summary: Summary }): ApnsMessage {
  const { topic, memo, summary } = params;
  const payload: AlertPayloadBody = {
    aps: {
      alert: {
        title: kindChip(memo.kind) ?? "Iris",
        body: truncate(summary.headline, ALERT_BODY_MAX),
      },
      "mutable-content": 1,
      category: "MEMO_DONE",
      "thread-id": "memo",
      sound: "default",
    },
    memo: memo.id,
  };
  return {
    headers: { topic, pushType: "alert", priority: 10, collapseId: memo.id },
    payload,
  };
}

/**
 * A post: the sender's title and the body's first sentence. `memo` is the post's own id (a tap opens it like a finished memo),
 * `thread` the conversation. The collapse id is the post, so a later post keeps the earlier banner, and `thread-id` stacks the
 * banners of one conversation.
 */
export function buildPostAlert(params: {
  topic: string;
  postId: string;
  threadId: string;
  title: string;
  body: string;
}): ApnsMessage {
  const { topic, postId, threadId, title, body } = params;
  const payload: AlertPayloadBody = {
    aps: {
      alert: { title: truncate(title, NOTICE_TITLE_MAX), body: truncate(body, ALERT_BODY_MAX) },
      "mutable-content": 1,
      category: "MEMO_DONE",
      "thread-id": threadId,
      sound: "default",
    },
    memo: postId,
    thread: threadId,
  };
  return {
    headers: {
      topic,
      pushType: "alert",
      priority: 10,
      collapseId: clipBytes(postId, COLLAPSE_ID_MAX_BYTES),
    },
    payload,
  };
}

/**
 * A new ask, and its one reminder: the sender's name as the title, the question as the body, the options as the notification's
 * actions. The collapse id is the ask id, so a reminder replaces the banner it reminds of. The schema caps (a 160-character question,
 * a 40-character sender name, five options of 40 characters) keep the largest ask far under `MAX_PAYLOAD_BYTES`; no label is cut.
 */
export function buildAskAlert(params: { topic: string; ask: Ask; badge: number }): ApnsMessage {
  const { topic, ask, badge } = params;
  const { request } = ask;
  const payload: AskAlertBody = {
    aps: {
      alert: { title: request.from, body: request.question },
      badge,
      sound: "default",
      category: "ASK",
      "thread-id": "asks",
    },
    ask: {
      id: ask.id,
      options: request.options.map(({ id, label, destructive }) => ({ id, label, destructive })),
      text: request.text,
    },
  };
  return { headers: { topic, pushType: "alert", priority: 10, collapseId: ask.id }, payload };
}

/**
 * An ask no longer open (answered, lapsed or withdrawn): a silent background push that names it and sets the badge, so every device
 * takes its banner away. No alert and no sound; Apple wants priority 5 for a background push.
 */
export function buildAskClosed(params: { topic: string; id: string; badge: number }): ApnsMessage {
  const { topic, id, badge } = params;
  const payload: AskClosedBody = { aps: { "content-available": 1, badge }, askClosed: id };
  return { headers: { topic, pushType: "background", priority: 5 }, payload };
}

/** Cuts to at most `maxBytes` UTF-8 bytes on a code point boundary. */
function clipBytes(text: string, maxBytes: number): string {
  const encoder = new TextEncoder();
  let out = "";
  let size = 0;
  for (const point of text) {
    size += encoder.encode(point).length;
    if (size > maxBytes) break;
    out += point;
  }
  return out;
}

/**
 * A banner that belongs to no memo: title and body only, no category, no custom key, so a tap just opens the app. `thread-id` groups
 * these apart from the memo banners. `key` becomes the collapse id (clipped to APNs' 64 bytes) so a re-send replaces the banner.
 */
export function buildNotice(params: {
  topic: string;
  title: string;
  body: string;
  key?: string;
}): ApnsMessage {
  const { topic, title, body, key } = params;
  const collapseId = key === undefined ? "" : clipBytes(key, COLLAPSE_ID_MAX_BYTES);
  return {
    headers: {
      topic,
      pushType: "alert",
      priority: 10,
      ...(collapseId && { collapseId }),
    },
    payload: {
      aps: {
        alert: { title: truncate(title, NOTICE_TITLE_MAX), body: truncate(body, ALERT_BODY_MAX) },
        sound: "default",
        "thread-id": "notice",
      },
    },
  };
}
