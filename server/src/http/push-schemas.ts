import { t } from "elysia";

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
 * `MEMO_DONE` announces a finished memo.
 */
export const AlertPayload = t.Object({
  aps: t.Object({
    alert: t.Object({ title: t.String(), body: t.String() }),
    "mutable-content": t.Literal(1),
    category: t.Literal("MEMO_DONE"),
    "thread-id": t.Literal("memo"),
    sound: t.Literal("default"),
  }),
  memo: t.String(),
});
