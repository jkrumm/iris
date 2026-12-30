import { t } from "elysia";
import { ASK_TEXT_MODES } from "../ask/ask.js";

// The push shapes the Swift clients decode (built by `notify/payloads.ts`); `contracts/` exports them.

const LIVE_ACTIVITY_PHASES = ["processing", "done", "failed"] as const;

/**
 * The client's `MemoAttributes.ContentState` as plain camelCase JSON (Apple: no custom encoding
 * strategies). `inputName` is deliberately absent: the device knows it and the Swift side declares it optional.
 */
export const ContentState = t.Object({
  phase: t.UnionEnum([...LIVE_ACTIVITY_PHASES]),
  routeChip: t.Optional(t.String()),
  headline: t.Optional(t.String()),
  hasReply: t.Boolean(),
});

/**
 * The whole alert body: Apple's `aps` dict plus the custom `memo` key (the memo id) the app routes on.
 * `MEMO_DONE` announces a finished memo or a post; a post's alert also names its conversation in `thread`.
 */
export const AlertPayload = t.Object({
  aps: t.Object({
    alert: t.Object({ title: t.String(), body: t.String() }),
    "mutable-content": t.Literal(1),
    category: t.Literal("MEMO_DONE"),
    // What the banners stack under: `memo` for finished memos, the conversation for posts.
    "thread-id": t.String(),
    sound: t.Literal("default"),
  }),
  memo: t.String(),
  thread: t.Optional(t.String()),
});

/**
 * A new ask or its one reminder (`buildAskAlert`): the sender's name as the title, the question as the body, and the options the
 * notification offers. `ask.id` is also the collapse id, so a reminder replaces the banner.
 */
export const AskAlertPayload = t.Object({
  aps: t.Object({
    alert: t.Object({ title: t.String(), body: t.String() }),
    badge: t.Number({ multipleOf: 1 }),
    sound: t.Literal("default"),
    category: t.Literal("ASK"),
    "thread-id": t.Literal("asks"),
  }),
  ask: t.Object({
    id: t.String(),
    options: t.Array(t.Object({ id: t.String(), label: t.String(), destructive: t.Boolean() })),
    text: t.UnionEnum([...ASK_TEXT_MODES]),
  }),
});

/** An ask no longer open: a silent background push (`content-available`) that names it and carries the new badge. */
export const AskClosedPayload = t.Object({
  aps: t.Object({ "content-available": t.Literal(1), badge: t.Number({ multipleOf: 1 }) }),
  askClosed: t.String(),
});
