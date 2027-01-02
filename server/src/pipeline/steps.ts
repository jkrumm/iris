import { createKeyedQueue } from "../memo/keyed-queue.js";
import {
  clipCodePoints,
  continuedThread,
  DETAIL_MAX,
  HEADLINE_MAX,
  type HandlerStep,
  type Memo,
  needsGist,
  runsAct,
  threadTitle,
  CHAT_ROUTE,
  TRANSCRIBE_ROUTE,
  type Summary,
} from "../memo/memo.js";
import { requestOf, type Presets } from "../memo/presets.js";
import type { ReplyProgress } from "../memo/progress.js";
import type { LateResult, LateWork, StepHandlers } from "../memo/runner.js";
import { isShortReply } from "../memo/speech-text.js";
import type { ReplyAssets } from "../memo/reply-assets.js";
import type { ReplyAsks } from "../memo/reply-asks.js";
import type { AudioStore } from "../ports/audio.js";
import type { DeliveryProgress, Destination } from "../ports/destination.js";
import type { StoredImage } from "../ports/images.js";
import type { Notifier } from "../ports/notifier.js";
import type { CallTurns } from "../call/service.js";
import { ANSWER_HEADING, chatsPreface, postsPreface, turnContext } from "../post/post.js";
import type { FactoryChat } from "../ports/factory-chat.js";
import type { Images } from "../media/images.js";
import type { Summarizer } from "../ports/summarizer.js";
import type { Transcriber } from "../ports/transcriber.js";
import type { MemoStore } from "../memo/store.js";
import { log } from "../telemetry/log.js";
import { getActiveSpan } from "../telemetry/trace.js";

// Each step is a pure function of (memo, ports): it reads what earlier steps stored on the memo,
// returns its own result as a patch and never writes the store itself, so it is safe to re-run.

// How long a turn waits for the turn ahead of it in the same Hermes thread: the size of a hang guard, since a turn has
// an idle watchdog but no wall-clock cap.
const THREAD_WAIT_MS = 1_800_000;

/** What notify announces when neither triage nor Hermes gave a headline: the transcript clipped to one, nothing is stored. */
function transcriptSummary(transcript: string): Summary {
  const text = transcript.replace(/\s+/g, " ").trim();
  return {
    headline: clipCodePoints(text, HEADLINE_MAX),
    detail: clipCodePoints(text, DETAIL_MAX),
    spoken: "",
  };
}

/** What a step records of a cost it priced itself: `costEstimated` in its stored `usage`, so a reader tells it from a reported one. */
const costNote = (r: { costEstimated?: boolean }) =>
  r.costEstimated ? { costEstimated: true } : {};

/** The span's `cost_estimated`: set whenever the step has a cost, false for one the downstream reported. */
const costAttributes = (r: { costUsd?: number; costEstimated?: boolean }) =>
  r.costUsd === undefined ? {} : { cost_estimated: r.costEstimated === true };

function required<T>(value: T | null, what: string, step: HandlerStep): T {
  if (value === null) throw new Error(`${step}: memo has no ${what}`);
  return value;
}

export function createStepHandlers(deps: {
  store: MemoStore;
  audio: AudioStore;
  transcriber?: Transcriber | undefined;
  /** Hermes, where every memo but a `transcribe` one goes; absent, `act` has no handler and memos wait at `transcribed`. */
  destination?: Destination | undefined;
  /** The factory's chats, where a memo with a receiver goes instead; absent, such a memo waits at `transcribed`. */
  factoryChat?: FactoryChat | undefined;
  /** agw `triage`, behind `summarize`; absent, the step fails and is skipped (it is optional). */
  summarizer?: Summarizer | undefined;
  /** Renders the reply's Mermaid blocks once it is delivered; absent, a reply stays plain markdown. */
  replyAssets?: ReplyAssets | undefined;
  notifier: Notifier;
  /** A reply that holds an open ask is announced by the ask's alert; absent, every memo gets its own. */
  replyAsks?: Pick<ReplyAsks, "pending"> | undefined;
  /** Relays Hermes's text and tool starts to clients while `act` runs; absent, a turn shows no progress. */
  progress?: ReplyProgress | undefined;
  /** The model presets: absent, a turn asks Hermes for no model. */
  presets?: Presets | undefined;
  /** The stored copies of a memo's pictures, which `act` sends along; absent, a memo with pictures fails at `act`. */
  images?: Pick<Images, "read"> | undefined;
  /** The turns a live call handed to Hermes: they run in mode `call` with the call's exchanges in front, and the voice reads their reply while the call is on. */
  calls?: CallTurns | undefined;
}): StepHandlers {
  const {
    store,
    audio,
    transcriber,
    destination,
    factoryChat,
    summarizer,
    replyAssets,
    notifier,
    progress,
    replyAsks,
    presets,
    images,
    calls,
  } = deps;

  // Turns into one Hermes session run one at a time (a session's key is its thread id, else the opening memo's id): a second memo for the same thread waits for the first's reply, up
  // to `THREAD_WAIT_MS`; past that it fails and names the turn ahead (`POST /retry` re-queues it). The wait gives up the
  // runner's `driveAll` slot (`whileWaiting`), so a parked waiter never keeps an unrelated memo from starting.
  const inThread = createKeyedQueue({ maxWaitMs: THREAD_WAIT_MS });
  // The answering turns Hermes has had since this start: the queue lets the next one in before this one's reply is committed.
  const delivered = new Set<string>();
  const handlers: StepHandlers = {};

  if (transcriber) {
    handlers.transcribe = async ({ memo }) => {
      const segmentPaths = store
        .listSegmentIndices(memo.id)
        .filter((index) => memo.segmentCount === null || index < memo.segmentCount)
        .toSorted((a, b) => a - b)
        .map((index) => audio.path({ id: memo.id, index }));
      const result = await transcriber.transcribe({ memoId: memo.id, segmentPaths });
      // The transcriber already encoded the recording: keep it so the first playback request is a file read, not a second concat.
      // A cache write that fails costs only that second concat later, never the transcript.
      if (result.recording) {
        await audio.putCombined({ id: memo.id, bytes: result.recording }).catch((err: unknown) =>
          log("memo.recording_store_failed", {
            memo_id: memo.id,
            error: err instanceof Error ? err.message : String(err),
          }),
        );
      }
      if (result.text.trim() === "") throw new Error("empty transcript");
      getActiveSpan().setAttributes({
        audio_seconds: result.audioSeconds,
        transcript_chars: result.text.length,
        cost_usd: result.costUsd,
        ...costAttributes(result),
      });
      return {
        patch: { transcript: result.text, audioSeconds: result.audioSeconds },
        usage: { audioSeconds: result.audioSeconds, ...costNote(result) },
        ...(result.costUsd !== undefined && { costUsd: result.costUsd }),
      };
    };
  }

  // Without Hermes there is nothing to hand the memo to: it waits at `transcribed` until one is configured.
  if (destination) {
    handlers.act = async ({ memo, whileWaiting, changed }) => {
      const transcript = required(memo.transcript, "transcript", "act");
      // A reply into a thread goes to the Hermes session that holds it.
      const threadId = continuedThread(memo);
      // A task of a live call: Hermes is told so, and what was said on the call goes in front of it.
      const callTask = calls?.taskOf(memo.id) ?? null;
      // Read inside the thread's queue (below), so an answer queued behind another does not repeat what that one carried.
      const conversation = () =>
        threadId
          ? turnContext({
              memoId: memo.id,
              turns: store.listThreadMemos(threadId),
              delivered,
              told: store.listToldChats(threadId),
            })
          : null;
      // The turn starts when delivery does (not while queued behind the thread) and ends with the handler, so a client
      // connecting during asset rendering still sees the partial.
      let turn: ReturnType<ReplyProgress["begin"]> | undefined;
      // The preset the turn runs on; a memo with none (or one the configuration dropped) runs on the default.
      const asked = presets?.resolve(memo.preset).preset;
      const onThread = asked && { preset: asked.id, presetRun: JSON.stringify(requestOf(asked)) };
      // Only this memo's own pictures: a turn that continues a conversation never repeats the earlier ones, Hermes keeps its history.
      const pictures: StoredImage[] = [];
      for (const { id } of memo.images) {
        const image = await images?.read(id);
        if (!image) throw new Error(`act: an image of memo ${memo.id} is gone`);
        pictures.push(image);
      }
      // Time behind the thread's turn ahead, told apart from the turn itself on the `memo.act` span.
      const queuedAt = performance.now();
      const deliver = async () => {
        getActiveSpan().setAttributes({ queued_ms: Math.round(performance.now() - queuedAt) });
        const current = progress?.begin(memo.id);
        turn = current;
        // A memo that opens its session gets its thread as the turn starts (a destination names that session after the memo),
        // so a follow-up sent while the reply streams continues it and waits behind this turn in the queue.
        if (memo.threadId === null) {
          const opened = store.openThread({
            memoId: memo.id,
            thread: {
              id: memo.id,
              kind: "hermes",
              title: threadTitle(transcript),
              ...onThread,
            },
          });
          if (opened) changed?.();
        }
        // The session runs on what its latest turn asked for, under that turn's preset id; a thread from before this was stored ran
        // on the configured preset of its id, one from before presets on the configured default. Read here, inside the thread's
        // queue, so it is the turn ahead's. Another id or another request (an entry edited under its id) locks the model again.
        const thread = threadId ? store.getThread(threadId) : undefined;
        const configured = presets?.configured(thread?.preset);
        const runningId = thread?.preset ?? configured?.id;
        const running = thread?.presetRun ?? (configured && JSON.stringify(requestOf(configured)));
        const context = conversation();
        const posts = context && context.posts.length > 0 ? postsPreface(context.posts) : null;
        const chats = context && context.chats.length > 0 ? chatsPreface(context.chats) : null;
        const preface = [
          // The posts' block ends with the heading of his message; without them this one carries it.
          chats && !posts ? `${chats}\n\n${ANSWER_HEADING}` : chats,
          posts,
          callTask?.preface ?? null,
        ].filter((part): part is string => part !== null);
        // A session still to be opened runs on whatever this turn names: there is nothing to switch.
        const switchModel =
          !context?.openSession &&
          Boolean(threadId && onThread) &&
          (runningId !== onThread?.preset || running !== onThread?.presetRun);
        const answer = await destination.deliver({
          memoId: memo.id,
          transcript,
          mode: callTask ? "call" : memo.mode,
          ...(threadId && { threadId }),
          ...(context?.openSession && { openSession: true }),
          ...(preface.length > 0 && { preface: preface.join("\n\n") }),
          ...(asked && { model: requestOf(asked) }),
          ...(switchModel && { switchModel: true }),
          ...(pictures.length > 0 && { images: pictures }),
          ...(current && { onProgress: (p: DeliveryProgress) => current.onProgress(p) }),
        });
        current?.finish(answer.replyText);
        if (context && context.chats.length > 0)
          store.markChatsTold(context.chats.map((c) => c.id));
        // The opening turn too: a follow-up queued behind it must count it as answered before its reply is committed.
        delivered.add(memo.id);
        return answer;
      };
      try {
        // A memo that opens its session queues under its own id, the id its session is named after: a retry of it from `act`
        // must not run beside a continuation delivering into that session.
        const delivery = await inThread(threadId ?? memo.id, deliver, {
          label: `memo ${memo.id}`,
          whileWaiting,
        });
        getActiveSpan().setAttributes({
          reply_chars: delivery.replyText.length,
          images: pictures.length,
          kind: delivery.meta?.kind ?? "",
          actions: delivery.meta?.actions.length ?? 0,
          ...(asked && { preset: asked.id }),
          cost_usd: delivery.costUsd,
          ...costAttributes(delivery),
        });
        await replyAssets?.sync({ memoId: memo.id, replyText: delivery.replyText });
        return {
          patch: {
            destinationRef: delivery.ref,
            replyText: delivery.replyText,
            ...(delivery.thread && {
              thread: { ...delivery.thread, ...onThread },
            }),
            // Always written, so a re-run of `act` replaces what the first run left.
            kind: delivery.meta?.kind ?? null,
            hermesHeadline: delivery.meta?.headline ?? null,
            actions: delivery.meta?.actions ?? [],
            activity: delivery.meta?.steps ?? [],
            ...(delivery.stopped && { stopped: true }),
          },
          usage: delivery.costEstimated
            ? { ...(delivery.usage as object | undefined), ...costNote(delivery) }
            : delivery.usage,
          ...(delivery.costUsd !== undefined && { costUsd: delivery.costUsd }),
        };
      } finally {
        turn?.end();
      }
    };
  }

  // A memo with a receiver goes to the factory by its id, outside the Hermes thread's queue: nothing answers it here.
  if (factoryChat) {
    handlers.actChat = async ({ memo, changed }) => {
      const to = required(memo.to, "receiver", "act");
      const title = threadTitle(required(memo.transcript, "transcript", "act"));
      const thread = { id: memo.threadId ?? memo.id, kind: "hermes" as const, title };
      // The conversation opens before delivery, so a follow-up can continue it while the factory is down.
      if (memo.threadId === null && store.openThread({ memoId: memo.id, thread })) changed?.();
      const chat = await factoryChat.say({ memoId: memo.id, to });
      return { patch: { chat, thread } };
    };
  }

  // Always present: without a summarizer (or when triage fails) the step fails and the runner skips it, `summarize` being optional.
  // Triage sees the transcript and the final reply only, never tool traffic; a `transcribe` memo has no reply and no Hermes turn.
  // Nothing but the headline waits for the notification. The gist is an extra of the extra: it lands after the step
  // (`late`), and a failed gist call leaves the headline and detail, it never fails the step. A Hermes memo that has its
  // own headline and a short reply (`isShortReply`) notifies with that headline and gets triage's summary late too; a
  // longer reply's banner and Siri answer are triage's, so that one still waits for it.
  handlers.summarize = async ({ memo }) => {
    if (!summarizer) throw new Error("summarize: no summarizer configured");
    const transcript = required(memo.transcript, "transcript", "summarize");
    const triage = async (): Promise<LateResult> => {
      const result = await summarizer.summarize({
        memoId: memo.id,
        route: memo.to ? CHAT_ROUTE : runsAct(memo.mode, memo.to) ? "hermes" : TRANSCRIBE_ROUTE,
        transcript,
        replyText: memo.replyText,
      });
      getActiveSpan().setAttributes({
        summary_chars: result.summary.headline.length + result.summary.detail.length,
        cost_usd: result.costUsd,
        ...costAttributes(result),
      });
      return {
        patch: { summary: result.summary },
        usage: result.usage,
        ...(result.costUsd !== undefined && { costUsd: result.costUsd }),
      };
    };
    const gist: LateWork[] = needsGist(transcript)
      ? [
          async () => {
            try {
              const transcriptGist = await summarizer.gist({ memoId: memo.id, transcript });
              getActiveSpan().setAttributes({ gist_chars: transcriptGist.length });
              return { patch: { transcriptGist } };
            } catch (err) {
              log("summarize.gist_failed", { memo_id: memo.id, error: String(err) });
              return null;
            }
          },
        ]
      : [];
    if (memo.hermesHeadline !== null && isShortReply(memo.replyText)) {
      return { late: [triage, ...gist] };
    }
    const { patch, usage, costUsd } = await triage();
    return { patch, usage, ...(costUsd !== undefined && { costUsd }), late: gist };
  };

  handlers.notify = async ({ memo }: { memo: Memo }) => {
    // The voice of a live call reads this reply aloud: a push would say it twice. After a hang-up the push is the reply's delivery.
    if (calls?.taskOf(memo.id)?.live) return {};
    // The headline: triage's, else the one Hermes put in its block, else the start of what was said (nothing is stored).
    const summary: Summary =
      memo.summary ??
      (memo.hermesHeadline !== null
        ? { headline: memo.hermesHeadline, detail: "", spoken: "" }
        : transcriptSummary(required(memo.transcript, "transcript", "notify")));
    const ask = replyAsks?.pending(memo.id);
    await notifier.notify({ memo, summary, ...(ask && { ask }) });
    return {};
  };

  return handlers;
}
