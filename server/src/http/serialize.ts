import type { Ask } from "../ask/ask.js";
import type { CallCost } from "../call/cost.js";
import type { CallEvent, StartedCall } from "../call/service.js";
import type { CallMessage, CallRecord } from "../call/store.js";
import type { CallTiming } from "../call/timing.js";
import { kindOf, type PinView } from "../pin/pin.js";
import type { MemoEvent } from "../memo/events.js";
import {
  isTyped,
  purgeAt,
  type Conversation,
  type Memo,
  type StepRecord,
  type Thread,
  type ThreadMessage,
} from "../memo/memo.js";
import type { PartialReply, ProgressEvent } from "../memo/progress.js";
import type { ToolStep } from "../memo/step-label.js";
import type { MemoDetail, ThreadDetail } from "../memo/service.js";
import type { Device } from "../ports/devices.js";

// The wire format is camelCase (docs/TDD.md §3). Every response shape is spelled out here, in
// the one file, so a domain rename can never change a contract by accident.

export const memoJson = (memo: Memo) => ({
  id: memo.id,
  mode: memo.mode,
  device: memo.device,
  startedAt: memo.startedAt,
  state: memo.state,
  failedStep: memo.failedStep,
  error: memo.error,
  segmentCount: memo.segmentCount,
  audioSeconds: memo.audioSeconds,
  transcript: memo.transcript,
  route: memo.route,
  destinationRef: memo.destinationRef,
  replyText: memo.replyText,
  ...(memo.from !== null && { from: memo.from }),
  ...(memo.quiet && { quiet: true as const }),
  ...(memo.to !== null && { to: memo.to }),
  // A line without a `url` (a factory with no Console address) is not on the wire.
  ...(memo.chat?.url !== undefined && { chat: { ...memo.chat, url: memo.chat.url } }),
  ...(memo.replyBlocks.length > 0 && { replyBlocks: memo.replyBlocks }),
  ...(memo.replyArtifacts.length > 0 && {
    replyArtifacts: memo.replyArtifacts.map((a) => ({
      index: a.index,
      kind: a.kind,
      ...(a.title !== null && { title: a.title }),
      ...(a.format !== null && { format: a.format }),
      assetId: a.id,
      bytes: a.bytes,
    })),
  }),
  ...(memo.replyAsk !== null && { replyAsk: memo.replyAsk }),
  summary: memo.summary,
  transcriptGist: memo.transcriptGist,
  ...(memo.threadId !== null && { threadId: memo.threadId }),
  ...(memo.preset !== null && { preset: memo.preset }),
  ...(isTyped(memo) && { typed: true as const }),
  ...(memo.kind !== null && { kind: memo.kind }),
  ...(memo.actions.length > 0 && { actions: memo.actions }),
  ...(memo.images.length > 0 && {
    images: memo.images.map((image, index) => ({
      index,
      width: image.width,
      height: image.height,
    })),
  }),
  ...(memo.stopped && { stopped: true as const }),
  done: memo.done,
  favorite: memo.favorite,
  archived: memo.archivedAt !== null,
  ...(memo.deletedAt !== null && { deletedAt: memo.deletedAt, purgeAt: purgeAt(memo) as string }),
  createdAt: memo.createdAt,
  updatedAt: memo.updatedAt,
});

/**
 * An item of a collapsed list: the conversation's newest memo, with the `conversation` block when it stands for one (a thread with
 * at least two live memos), whose `favorite` is true when any turn is a favorite.
 */
export const collapsedMemoJson = (memo: Memo, conversation: Conversation | undefined) => ({
  ...memoJson(memo),
  ...(conversation && {
    favorite: conversation.favorite,
    conversation: {
      id: conversation.id,
      title: conversation.title,
      turns: conversation.turns,
      ...(conversation.unread > 0 && { unread: conversation.unread }),
    },
  }),
});

const stepJson = (record: StepRecord) => ({
  step: record.step,
  status: record.status,
  startedAt: record.startedAt,
  finishedAt: record.finishedAt,
  error: record.error,
  usage: record.usage,
  costUsd: record.costUsd,
  attempts: record.attempts,
});

/** `partialReply` only while `act` is streaming text; omitted, not null, otherwise. */
export const detailJson = (
  { memo, steps, segmentCount }: MemoDetail,
  partialReply: PartialReply | null = null,
) => ({
  ...withActivity(memo),
  segmentCount,
  steps: steps.map(stepJson),
  ...(partialReply && { partialReply }),
});

export const threadJson = (thread: Thread) => ({
  id: thread.id,
  kind: thread.kind,
  title: thread.title,
  ...(thread.preset !== null && { preset: thread.preset }),
  createdAt: thread.createdAt,
  updatedAt: thread.updatedAt,
  lastMemoId: thread.lastMemoId,
  unread: thread.unread,
});

const messageJson = (message: ThreadMessage) => ({
  memoId: message.memoId,
  role: message.role,
  ...(message.from !== undefined && { from: message.from }),
  content: message.content,
  createdAt: message.createdAt,
});

export const threadDetailJson = ({ thread, memos, messages }: ThreadDetail) => ({
  thread: threadJson(thread),
  memos: memos.map(withActivity),
  messages: messages.map(messageJson),
});

export const eventJson = (event: MemoEvent) => ({
  id: event.id,
  state: event.state,
  step: event.step,
  failedStep: event.failedStep,
  error: event.error,
  at: event.at,
});

export const deltaJson = (event: Extract<ProgressEvent, { type: "delta" }>) => ({
  id: event.id,
  attempt: event.attempt,
  seq: event.seq,
  text: event.text,
});

/** One step of a turn on the wire; `step` numbers it, a step's later states repeat the number. `tool` is what shipped clients read. */
const toolStepJson = (step: ToolStep) => ({
  step: step.step,
  tool: step.tool,
  state: step.state,
  title: step.title,
  ...(step.detail !== undefined && { detail: step.detail }),
  ...(step.ms !== undefined && { ms: step.ms }),
});

export const activityJson = (event: Extract<ProgressEvent, { type: "activity" }>) => ({
  id: event.id,
  attempt: event.attempt,
  ...toolStepJson(event),
});

/** `activity` is on a memo's detail and on a conversation's memos, never on a list: omitted, not empty, without steps. */
const withActivity = (memo: Memo) => ({
  ...memoJson(memo),
  ...(memo.activity.length > 0 && { activity: memo.activity.map(toolStepJson) }),
});

/** Token presence, never the tokens: a registration response is not a place to echo credentials. */
export const deviceJson = (device: Device) => ({
  device: device.device,
  name: device.name,
  platform: device.platform,
  apnsEnv: device.apnsEnv,
  hasApnsToken: device.apnsToken !== null,
  hasPushToStartToken: device.pushToStartToken !== null,
  registeredAt: device.updatedAt,
});

/** An ask on the wire: the stored question, its state, answer and outcome (never the caller's key). */
export const askJson = (ask: Ask) => ({
  id: ask.id,
  origin: ask.origin,
  ...(ask.link && { memoId: ask.link.memoId, threadId: ask.link.threadId }),
  from: ask.request.from,
  question: ask.request.question,
  context: ask.request.context,
  attachment: ask.request.attachment,
  options: ask.request.options.map((o) => ({
    id: o.id,
    label: o.label,
    detail: o.detail,
    recommended: o.recommended,
    destructive: o.destructive,
  })),
  text: ask.request.text,
  fallback: ask.request.fallback,
  expiresAt: ask.request.expiresAt,
  url: ask.request.url,
  state: ask.state,
  createdAt: ask.createdAt,
  closedAt: ask.closedAt,
  answer: ask.answer,
  outcome: ask.outcome,
});

/** A pin without its card: what the list answers. */
export const pinListJson = (pin: PinView) => ({
  key: pin.key,
  title: pin.request.title,
  from: pin.request.from,
  summary: pin.request.summary,
  tone: pin.request.tone,
  kind: kindOf(pin.request.content),
  staleAfter: pin.request.staleAfter,
  stale: pin.stale,
  createdAt: pin.createdAt,
  updatedAt: pin.updatedAt,
  checkedAt: pin.checkedAt,
});

export const pinJson = (pin: PinView) => ({ ...pinListJson(pin), content: pin.request.content });

export const callJson = (call: CallRecord) => ({
  id: call.id,
  conversationId: call.conversationId,
  state: call.state,
  language: call.language,
  startedAt: call.startedAt,
  endedAt: call.endedAt,
  seconds: call.seconds === null ? null : Math.round(call.seconds),
  reason: call.reason,
});

export const startedCallJson = ({ record, answer, limits }: StartedCall) => ({
  ...callJson(record),
  ...(answer !== null && { answer }),
  limits: {
    maxSeconds: Math.round(limits.maxSeconds),
    idleSeconds: Math.round(limits.idleSeconds),
  },
});

export const callDetailJson = ({
  call,
  messages,
  cost,
  timing,
}: {
  call: CallRecord;
  messages: CallMessage[];
  cost: CallCost;
  timing?: CallTiming;
}) => ({
  call: callJson(call),
  messages: messages.map((message) => ({
    role: message.role,
    content: message.content,
    createdAt: message.createdAt,
  })),
  cost,
  ...(timing && { timing }),
});

export const callEventJson = (event: CallEvent) => ({
  id: event.id,
  state: event.state,
  reason: event.reason,
  activity: event.activity,
  tasks: event.tasks,
});
