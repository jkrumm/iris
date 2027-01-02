import { configured, MemoError } from "../memo/errors.js";
import type { MemoService } from "../memo/service.js";
import type { MemoState } from "../memo/memo.js";
import type { ReplyProgress } from "../memo/progress.js";
import type { MemoStore } from "../memo/store.js";
import type { PinService } from "../pin/service.js";
import type { Agenda } from "../ports/agenda.js";
import type { Destination } from "../ports/destination.js";
import type { Summarizer } from "../ports/summarizer.js";
import { systemTimer, type Clock, type Timer } from "../ports/clock.js";
import {
  LiveDoorError,
  type LiveDoor,
  type LiveEvent,
  type LiveSession,
  type LiveTransport,
  type Sideband,
} from "../ports/live.js";
import { log } from "../telemetry/log.js";
import { agendaContext, readAgenda } from "./agenda.js";
import {
  callHeadline,
  callTitle,
  failedCommentary,
  languageOf,
  messagesContext,
  onlyFillers,
  pinsContext,
  queuedCommentary,
  reasonOf,
  resultCommentary,
  sessionInstructions,
  startedCommentary,
  taskPreface,
  taskText,
  unclearCommentary,
  unfinished,
  type CallLanguage,
  type CallReason,
} from "./call.js";
import { type CallCost, callCost } from "./cost.js";
import type { CallMessage, CallRecord, CallStore } from "./store.js";
import { type CallTiming, createCallTimer, spanOf } from "./timing.js";
import { createCallTitles } from "./title.js";

/** The frame a client sees on `GET /events`: the call's state and, while Hermes works, the line of what it is doing. */
export interface CallEvent {
  id: string;
  state: "live" | "ended";
  reason: CallReason | null;
  /** What Hermes is doing now, in plain words; null when nothing runs. */
  activity: string | null;
  /** The requests Hermes has taken and not answered; the app sounds a tone on a rise and while it stays above 0. */
  tasks: number;
}
export type CallListener = (event: CallEvent) => void;

export interface StartedCall {
  record: CallRecord;
  /** The SDP answer of a WebRTC call; null for a websocket one. */
  answer: string | null;
  limits: { maxSeconds: number; idleSeconds: number };
}

/** What the `act` step needs of a call's Hermes turn: the exchanges in front of it, and whether the call is still on (the voice reads the result then, so no push). */
export interface CallTurns {
  taskOf(memoId: string): { preface: string | null; live: boolean } | null;
}

export interface CallService {
  /** An audio door is configured, so a call can be opened. */
  readonly connectable: boolean;
  /** Starts a call: a live session at the door, its sideband attached for the call's life. One call at a time. */
  start(params: {
    device: string;
    /** The phone's SDP offer (WebRTC). */
    offer?: string | undefined;
    /** A session with no media path, for runs without a phone (`make e2e`, the smoke). */
    websocket?: boolean | undefined;
    /** Continues this conversation (404 when unknown). */
    conversationId?: string | undefined;
    /** The device's language; English when it says so, else German. */
    language?: string | undefined;
  }): Promise<StartedCall>;
  /** Ends a call; repeatable (the stored record again). 404 for an unknown call. */
  end(id: string): Promise<CallRecord>;
  get(id: string): {
    call: CallRecord;
    messages: CallMessage[];
    cost: CallCost;
    /** Absent while the call is live, and for a call that recorded none. */
    timing?: CallTiming;
  };
  /** 1 while a call is on or starting: what /health counts as busy, so a restart waits. */
  liveCount(): number;
  readonly turns: CallTurns;
  /** Where the live call stands, for a listener that joins now; null without one. */
  current(): CallEvent | null;
  subscribe(listener: CallListener): () => void;
  /** Closes the calls an earlier process left live (boot). */
  recover(): Promise<void>;
  /** Drain: ends the live call so no new turn starts. */
  stop(): Promise<void>;
  /** Resolves once the call's endings and task loops are over. */
  idle(): Promise<void>;
}

/** The states in which a memo's reply is stored: the voice does not wait for summarize or notify. */
const REPLIED: ReadonlySet<MemoState> = new Set(["acted", "summarized", "notified"]);
const DEFAULT_SETTLE_MS = 800;
/** A task is taken at the latest this many settle times after its delegation. */
const SETTLE_CAP = 4;
/** This much of the voice (characters) is an answer, not a filler: what the caller said before it is dealt with, not part of the next task. */
const ANSWERED_CHARS = 100;
/** Words that begin this soon after a task was taken go on it, while nothing of its result was said. */
const CONTINUATION_MS = 10_000;
/** What the server wants said waits until the caller's transcript has been quiet this long, twice as long when he stopped mid-sentence. */
const DEFAULT_HOLD_MS = 3_000;
/** The caller's last words kept to tell whether he stopped mid-sentence. */
const TAIL_CHARS = 80;
const DEFAULT_PROGRESS_GAP_MS = 3_000;
const DEFAULT_FLUSH_MS = 1_500;
/** A stop Hermes does not take (turn queued, run not named, request failed) is asked again this often, until the turn ends or the server stops. */
const STOP_RETRY_MS = 500;
/** A call does not wait longer than this for the appointments it starts with. */
const DEFAULT_AGENDA_MS = 3_000;

interface Task {
  delegationId: string | null;
  text: string;
  /** The task waited behind another and was announced. */
  queued: boolean;
  /** `Timer.now()` when the task was taken, or last grew. */
  openedAt: number;
  /** Where its last word ends on the session's clock; null when not timed. */
  lastWord: number | null;
}

/** Something to be said aloud, waiting for the caller to finish. */
interface Held {
  delegationId: string | null;
  content: string;
  /** The memo whose reply this says, so a hang-up before it was said pushes it instead. */
  reply?: string;
}

/** The task whose Hermes turn runs and whose result the voice model has not been given. */
interface Waiting {
  memoId: string;
  text: string;
  openedAt: number;
  lastWord: number | null;
  /** The turn ran a step that may have changed something, so running it again could do that twice. */
  mayHaveActed: () => boolean;
  /** Gives the task up: its turn is stopped and its result is never said. */
  supersede: () => void;
}

interface Active {
  record: CallRecord;
  language: CallLanguage;
  sessionId: string;
  sideband: Sideband | null;
  /** Events that arrived before the call row was stored. */
  backlog: LiveEvent[] | null;
  /** The speaker of the run being collected, and what that speaker has said since the other spoke. */
  side: "owner" | "voice" | null;
  run: string;
  /** What the caller said since a delegation last took it: the next task's text. */
  heard: string;
  /** `Timer.now()` of the first words in `heard`. */
  heardFrom: number;
  /** Where the words in `heard` end on the session's clock. */
  heardEnd: number | null;
  timing: ReturnType<typeof createCallTimer>;
  /** How much the voice has said since the caller's last words. */
  answered: number;
  /** A delegation whose task is not read yet. */
  delegating: boolean;
  /** `Timer.now()` of the caller's last words. */
  heardAt: number;
  /** The end of what the caller has said. */
  tail: string;
  outbox: Held[];
  /** A wait for the caller to finish is pending. */
  releasing: boolean;
  /** Stores the run after a pause in the speech. */
  flushTimer: ReturnType<typeof setTimeout> | undefined;
  queue: Task[];
  running: boolean;
  waiting: Waiting | null;
  /** Requests taken and not yet answered or failed; a joined one counts once. */
  tasks: number;
  activity: string | null;
  lastProgressAt: number;
  lastProgress: string;
  timers: Set<ReturnType<typeof setTimeout>>;
  /** Cancels the waits for a delegation's task. */
  settling: Set<() => void>;
  ending: Promise<CallRecord> | null;
  /** Resolves when the call starts ending: a task waiting for Hermes stops waiting. */
  over: Promise<"ended">;
  markOver: () => void;
}

const mapDoorError = (err: unknown): never => {
  if (!(err instanceof LiveDoorError)) throw err;
  switch (err.kind) {
    case "busy":
      throw new MemoError("conflict", "the audio door already holds a live session");
    case "rejected":
      throw new MemoError("bad_request", "the audio door refused the call");
    default:
      throw new MemoError("unavailable", "the audio door could not open the call");
  }
};

export function createCallService(deps: {
  store: CallStore;
  /** Absent: starting a call is 503 `unavailable`. */
  door: LiveDoor | undefined;
  memos: Pick<MemoService, "createTextMemo" | "getThread" | "stop" | "subscribe">;
  memoStore: Pick<MemoStore, "getMemo">;
  /** `Destination.warmUp`, sent at every call start and never waited for; absent: none. */
  warmUp?: Destination["warmUp"] | undefined;
  /** Absent: a call starts without the appointments, and every calendar question is Hermes'. */
  agenda?: Agenda | undefined;
  agendaTimeoutMs?: number;
  /** Names an ended call; absent: it keeps its length as its headline. */
  summarizer?: Pick<Summarizer, "title"> | undefined;
  /** A memo changed without its pipeline moving (a call got its title): clients fetch it again. */
  memoChanged?: ((memoId: string) => void) | undefined;
  /** Absent: a call starts without the pins. */
  pins?: Pick<PinService, "list"> | undefined;
  /** Pushes a reply the call never said: its `notify` step had left it to the voice. Absent: it stays in the conversation only. */
  pushReply?: ((memoId: string) => Promise<unknown>) | undefined;
  /** Absent: Hermes's tool steps are not forwarded. */
  progress?: Pick<ReplyProgress, "subscribe"> | undefined;
  clock: Clock;
  newId?: () => string;
  /** How long the caller's transcript must be quiet after a delegation before it is read, since it can lag the event; tests set 0. */
  settleMs?: number;
  /** What times that wait; default the host's. */
  timer?: Timer;
  /** The least time between two progress lines to the voice model. */
  progressGapMs?: number;
  /** How long the caller must have been quiet before anything is said aloud for the server; 0 says it at once. */
  holdMs?: number;
  /** A speaker's run is stored as a message once it has been quiet this long, so the conversation shows it while the call goes on. */
  flushMs?: number;
}): CallService {
  const { store, door, memos, memoStore, agenda, pins, progress, clock } = deps;
  const agendaTimeoutMs = deps.agendaTimeoutMs ?? DEFAULT_AGENDA_MS;
  const newId = deps.newId ?? (() => crypto.randomUUID());
  const settleMs = deps.settleMs ?? DEFAULT_SETTLE_MS;
  const settleTimer = deps.timer ?? systemTimer;
  const progressGapMs = deps.progressGapMs ?? DEFAULT_PROGRESS_GAP_MS;
  const flushMs = deps.flushMs ?? DEFAULT_FLUSH_MS;
  const holdMs = deps.holdMs ?? DEFAULT_HOLD_MS;
  const listeners = new Set<CallListener>();
  let active: Active | undefined;
  let starting = false;
  const lingering = new Set<Promise<unknown>>();
  let stopping = false;
  /** Gives up the warm-up turns still running when the server drains. */
  const warming = new AbortController();

  /**
   * Wakes an idle Hermes while the call is set up, so the first task does not pay for it; its failure is a log line. Resolves with
   * what the turn cost (null when not known); undefined when there is nothing to warm.
   */
  const warmHermes = (): Promise<number | null> | undefined => {
    if (!deps.warmUp) return;
    const since = performance.now();
    const ms = () => Math.round(performance.now() - since);
    const work = deps.warmUp(warming.signal).then(
      ({ costUsd }) => {
        log("call.warmed_up", { ms: ms(), cost_usd: costUsd });
        return costUsd ?? null;
      },
      (err: unknown) => {
        log("call.warm_up_failed", { ms: ms(), error: String(err) });
        return null;
      },
    );
    lingering.add(work);
    void work.finally(() => lingering.delete(work));
    return work;
  };

  /** Asks the door to close a session nobody holds a record of; a failure is the door's caps' to settle. */
  const closeQuietly = (sessionId: string) => {
    void door?.close(sessionId).catch((err: unknown) => {
      log("call.door_close_failed", { error: String(err) });
    });
  };

  const now = () => clock.now();
  const iso = () => now().toISOString();

  const titles = createCallTitles({
    store,
    summarizer: deps.summarizer,
    changed: (ids) => {
      for (const id of ids) deps.memoChanged?.(id);
    },
    now: iso,
  });
  const titling = new Set<Promise<void>>();
  /** Never awaited by a hang-up. A drain starts none and waits for none: the call stays pending for the next boot. */
  const nameCall = (id: string) => {
    if (stopping) return Promise.resolve();
    const work = titles.make(id);
    titling.add(work);
    void work.finally(() => titling.delete(work));
    return work;
  };

  /** Today's and tomorrow's appointments as instructions; empty, and logged, when they cannot be read in time. */
  const agendaBlock = async (language: CallLanguage) => {
    if (!agenda) return "";
    const signal = AbortSignal.timeout(agendaTimeoutMs);
    const late = new Promise<never>((_, reject) => {
      signal.addEventListener("abort", () => reject(new Error("timed out")), { once: true });
    });
    try {
      const at = now();
      const appointments = await Promise.race([
        readAgenda({ agenda, now: at, days: 2, signal }),
        late,
      ]);
      return agendaContext({ appointments, now: at, language });
    } catch (err) {
      log("call.agenda_unread", { error: String(err) });
      return "";
    }
  };

  const publish = (event: CallEvent) => {
    for (const listener of Array.from(listeners)) {
      try {
        listener(event);
      } catch (err) {
        log("call.listener_error", { call_id: event.id, error: String(err) });
      }
    }
  };
  const snapshot = (call: Active, ended?: CallRecord): CallEvent => ({
    id: call.record.id,
    state: ended ? "ended" : "live",
    reason: ended?.reason ?? null,
    activity: ended ? null : call.activity,
    tasks: ended ? 0 : call.tasks,
  });

  const announce = (call: Active, ended?: CallRecord) => publish(snapshot(call, ended));
  /** The request is over, answered or not: its progress line goes and the count drops. */
  const taskOver = (call: Active) => {
    call.tasks -= 1;
    call.activity = null;
    announce(call);
  };

  const send = (call: Active, event: LiveEvent) => {
    try {
      call.sideband?.send(event);
    } catch (err) {
      log("call.send_failed", { call_id: call.record.id, type: event.type, error: String(err) });
    }
  };
  /**
   * Says what is held once the caller is done. Commentary makes the voice speak whether or not he does, and the provider has no
   * event that stops it over a sideband, so it is not sent while his words still come.
   */
  const release = (call: Active) => {
    if (call.releasing || call.ending) return;
    const quiet = unfinished(call.tail) ? holdMs * 2 : holdMs;
    const wait = holdMs <= 0 ? 0 : call.heardAt + quiet - settleTimer.now();
    if (wait <= 0) {
      for (const held of call.outbox.splice(0)) {
        call.timing.commentarySent(held.reply ?? null);
        send(call, {
          type: "session.commentary.append",
          delegation_id: held.delegationId,
          content: held.content,
        });
      }
      return;
    }
    call.releasing = true;
    const cancel = settleTimer.after(wait, () => {
      call.settling.delete(cancel);
      call.releasing = false;
      release(call);
    });
    call.settling.add(cancel);
  };
  const say = (call: Active, delegationId: string | null, content: string, reply?: string) => {
    call.outbox.push({ delegationId, content, ...(reply !== undefined && { reply }) });
    release(call);
  };
  const think = (call: Active, delegationId: string | null, content: string) =>
    send(call, { type: "session.thinking.append", delegation_id: delegationId, content });

  const track = (call: Active, work: Promise<unknown>) => {
    const settled = work.catch((err: unknown) =>
      log("call.work_failed", { call_id: call.record.id, error: String(err) }),
    );
    lingering.add(settled);
    void settled.finally(() => lingering.delete(settled));
  };

  // ── What the call hears ────────────────────────────────────────────────────

  /** Drops the pending pause timer: its run is stored now, or the next speech starts a new pause. */
  const cancelFlush = (call: Active) => {
    if (call.flushTimer === undefined) return;
    clearTimeout(call.flushTimer);
    call.timers.delete(call.flushTimer);
    call.flushTimer = undefined;
  };

  /** Stores the run being collected as one message of the call's own speech. */
  const flushRun = (call: Active) => {
    cancelFlush(call);
    const content = call.run.replace(/\s+/g, " ").trim();
    call.run = "";
    if (content === "" || call.side === null) return;
    store.addMessage({ callId: call.record.id, role: call.side, content, at: iso() });
    announce(call);
  };

  const hear = (call: Active, side: "owner" | "voice", event: LiveEvent) => {
    const delta = event["delta"];
    if (typeof delta !== "string" || delta === "") return;
    // The provider sends blank deltas after a speaker's last word: they are no speech to time.
    const said = delta.trim() !== "";
    const span = said ? spanOf(event) : null;
    if (said) call.timing.spoke(side, span);
    if (call.side !== side) {
      flushRun(call);
      call.side = side;
    }
    call.run += delta;
    if (side === "voice") call.answered += delta.length;
    if (side === "owner") {
      // What it answered itself (small talk, an appointment from the call's list) never reaches Hermes with a later task.
      if (call.answered >= ANSWERED_CHARS && !call.delegating) {
        call.heard = "";
        call.heardEnd = null;
      }
      if (span) call.heardEnd = Math.max(call.heardEnd ?? 0, span.end);
      call.answered = 0;
      const now = settleTimer.now();
      call.heardFrom = call.heard === "" ? now : Math.min(call.heardFrom, now);
      call.heard += delta;
      call.tail = (call.tail + delta).slice(-TAIL_CHARS);
      call.heardAt = settleTimer.now();
    }
    cancelFlush(call);
    const timer = setTimeout(() => flushRun(call), flushMs);
    call.flushTimer = timer;
    call.timers.add(timer);
  };

  // ── A task: one Hermes turn in the call's conversation ─────────────────────

  /** Resolves `ok` once the memo's reply is stored, `failed` when its pipeline failed; relays the turn's tool steps meanwhile. */
  const awaitReply = (call: Active, memoId: string, task: Task) => {
    let settle: (outcome: "ok" | "failed") => void = () => undefined;
    const done = new Promise<"ok" | "failed">((resolve) => {
      settle = resolve;
    });
    const check = () => {
      const memo = memoStore.getMemo(memoId);
      if (!memo) return;
      if (memo.state === "failed") settle("failed");
      else if (REPLIED.has(memo.state) && memo.replyText !== null) settle("ok");
    };
    const offMemo = memos.subscribe((event) => {
      if (event.id === memoId) check();
    });
    // Without the steps nothing can be told about the turn.
    let acted = progress === undefined;
    const offProgress = progress?.subscribe((event) => {
      if (event.type === "activity" && event.id === memoId && event.state === "started") {
        if (!event.reads) acted = true;
        relay(call, task, event.title);
      }
    });
    return {
      done,
      check,
      mayHaveActed: () => acted,
      stop: () => {
        offMemo();
        offProgress?.();
      },
    };
  };

  /** What Hermes is doing: it informs the voice model, never to be said (a line said as commentary made it invent the result); at most one every `progressGapMs`. */
  const relay = (call: Active, task: Task, title: string) => {
    call.activity = title;
    announce(call);
    const at = now().getTime();
    if (
      title === call.lastProgress ||
      (call.lastProgressAt !== 0 && at - call.lastProgressAt < progressGapMs)
    ) {
      return;
    }
    call.lastProgressAt = at;
    call.lastProgress = title;
    think(call, task.delegationId, title);
  };

  /** Stops a superseded task's turn, asking again while it has not started one; the new task runs behind it in its thread. */
  const stopTurn = async (memoId: string) => {
    // A turn still queued behind its thread has no run to stop yet; its memo ends replied or failed within the queue's wait.
    for (;;) {
      if (stopping) break;
      const memo = memoStore.getMemo(memoId);
      if (!memo || memo.state === "failed" || REPLIED.has(memo.state)) return;
      try {
        await memos.stop(memoId);
        return;
      } catch (err) {
        // A refused or timed-out request is asked again too: the half task must not run on beside the joined one.
        const again =
          err instanceof MemoError && (err.code === "not_running" || err.code === "unavailable");
        if (!again) throw err;
      }
      await new Promise((resolve) => setTimeout(resolve, STOP_RETRY_MS));
    }
    log("call.task_not_stopped", { memo_id: memoId });
  };

  const runTask = async (call: Active, task: Task, close: () => void) => {
    const callId = call.record.id;
    const memoId = newId();
    flushRun(call);
    store.addTask({
      memoId,
      callId,
      preface: taskPreface(store.messages(callId), call.language),
      at: iso(),
    });
    call.timing.task(memoId, task.lastWord);
    const waiting = awaitReply(call, memoId, task);
    try {
      memos.createTextMemo({
        id: memoId,
        mode: "hermes",
        device: call.record.device,
        startedAt: iso(),
        text: task.text,
        threadId: call.record.conversationId,
      });
    } catch (err) {
      waiting.stop();
      log("call.task_failed", { call_id: callId, memo_id: memoId, error: String(err) });
      close();
      say(call, task.delegationId, failedCommentary(call.language));
      return;
    }
    log("call.task", { call_id: callId, memo_id: memoId, queued: task.queued });
    let giveUp: () => void = () => undefined;
    const superseded = new Promise<"superseded">((resolve) => {
      giveUp = () => resolve("superseded");
    });
    call.waiting = {
      memoId,
      text: task.text,
      openedAt: task.openedAt,
      lastWord: task.lastWord,
      mayHaveActed: waiting.mayHaveActed,
      supersede: () => giveUp(),
    };
    waiting.check();
    try {
      const outcome = await Promise.race([waiting.done, call.over, superseded]);
      // The call is over: the turn finishes by itself and its reply lands in the conversation with a push.
      if (outcome === "ended" || outcome === "superseded") return;
      close();
      const reply = memoStore.getMemo(memoId)?.replyText ?? null;
      if (outcome === "failed" || reply === null) {
        say(call, task.delegationId, failedCommentary(call.language));
        return;
      }
      say(call, task.delegationId, resultCommentary(reply, call.language), memoId);
    } finally {
      call.waiting = null;
      waiting.stop();
    }
  };

  const drain = async (call: Active) => {
    if (call.running) return;
    call.running = true;
    try {
      for (let task = call.queue.shift(); task; task = call.queue.shift()) {
        if (call.ending) return;
        if (task.queued) think(call, task.delegationId, startedCommentary(call.language));
        let closed = false;
        const close = () => {
          if (closed) return;
          closed = true;
          taskOver(call);
        };
        try {
          await runTask(call, task, close);
        } catch (err) {
          // A request that could not be run is no longer open: the count says so.
          close();
          throw err;
        }
      }
    } finally {
      call.running = false;
    }
  };

  /**
   * Whether a delegation's words go on an open task: the task stops mid-sentence, or the words began soon after it was taken.
   * The voice model delegates at each pause, and neither case nor punctuation of the transcript tells where a request ends.
   */
  const continues = (open: Pick<Task, "text" | "openedAt">, since: number): boolean =>
    unfinished(open.text) || since - open.openedAt <= CONTINUATION_MS;

  /**
   * The words of a delegation that continue the task before it: the waiting one is
   * rewritten, the running one is stopped and run again with both. False when they are a task of their own.
   */
  const join = (
    call: Active,
    delegationId: string | null,
    text: string,
    lastWord: number | null,
  ): boolean => {
    const now = settleTimer.now();
    const last = call.queue.at(-1);
    if (last) {
      if (!continues(last, call.heardFrom)) return false;
      last.text = taskText(`${last.text} ${text}`);
      last.delegationId = delegationId;
      last.openedAt = now;
      last.lastWord = lastWord;
      return true;
    }
    const running = call.waiting;
    // A turn that may have acted finishes, and the addition is answered after it.
    if (!running || running.mayHaveActed() || !continues(running, call.heardFrom)) return false;
    call.waiting = null;
    call.activity = null;
    call.queue.push({
      delegationId,
      text: taskText(`${running.text} ${text}`),
      queued: false,
      openedAt: now,
      lastWord,
    });
    call.timing.drop(running.memoId);
    log("call.task_joined", { call_id: call.record.id, memo_id: running.memoId });
    running.supersede();
    track(call, stopTurn(running.memoId));
    return true;
  };

  /** The model delegated: the event names the delegation, never the task, so the task is what the caller said since the last one. */
  const delegate = (call: Active, event: LiveEvent) => {
    const delegation = event["delegation"] as { id?: unknown; target?: unknown } | undefined;
    if (delegation?.target !== undefined && delegation.target !== "client") {
      log("call.delegation_ignored", {
        call_id: call.record.id,
        target: typeof delegation.target === "string" ? delegation.target : "unknown",
      });
      return;
    }
    const delegationId = typeof delegation?.id === "string" ? delegation.id : null;
    // Empty silent context cancels the acknowledgement the provider would otherwise request, over his next words.
    if (delegationId !== null) think(call, delegationId, "");
    call.delegating = true;
    const take = () => {
      call.delegating = false;
      flushRun(call);
      const text = taskText(call.heard);
      const lastWord = call.heardEnd;
      call.heard = "";
      call.heardEnd = null;
      if (call.ending) return;
      if (text === "") {
        // The model can delegate one request twice: with a task on its way there is nothing to ask him to repeat.
        if (call.running || call.queue.length > 0) return;
        say(call, delegationId, unclearCommentary(call.language));
        return;
      }
      if (onlyFillers(text)) {
        // He is still thinking: the sounds go in front of what he says next.
        call.heard = `${text} `;
        call.heardEnd = lastWord;
        // The window is measured from the request's own words, not from these.
        call.heardFrom = Number.POSITIVE_INFINITY;
        return;
      }
      if (join(call, delegationId, text, lastWord)) return;
      const queued = call.running || call.queue.length > 0;
      call.queue.push({ delegationId, text, queued, openedAt: settleTimer.now(), lastWord });
      call.tasks += 1;
      announce(call);
      if (queued) think(call, delegationId, queuedCommentary(call.language));
      track(call, drain(call));
    };
    if (settleMs <= 0) return take();
    // The transcript lags the event: take the task once the caller's words stop coming, but never wait on someone who talks on.
    const latest = settleTimer.now() + settleMs * SETTLE_CAP;
    const wait = (ms: number) => {
      const cancel = settleTimer.after(ms, () => {
        call.settling.delete(cancel);
        const now = settleTimer.now();
        const due = Math.min(call.heardAt + settleMs, latest);
        if (due > now) wait(due - now);
        else take();
      });
      call.settling.add(cancel);
    };
    wait(settleMs);
  };

  // ── The call's life ────────────────────────────────────────────────────────

  const finish = (call: Active, reason: CallReason, doorSeconds?: number): Promise<CallRecord> => {
    if (call.ending) return call.ending;
    call.markOver();
    for (const timer of call.timers) clearTimeout(timer);
    call.timers.clear();
    for (const cancel of call.settling) cancel();
    call.settling.clear();
    call.ending = (async () => {
      flushRun(call);
      call.side = null;
      const closed = await door?.close(call.sessionId).catch((err: unknown) => {
        log("call.door_close_failed", { call_id: call.record.id, error: String(err) });
        return null;
      });
      call.sideband?.close();
      const elapsed = Math.max(0, (now().getTime() - Date.parse(call.record.startedAt)) / 1000);
      const seconds = closed?.seconds ?? doorSeconds ?? elapsed;
      const timing = call.timing.figures();
      const record =
        store.end({
          id: call.record.id,
          at: iso(),
          reason,
          seconds,
          costUsd: closed?.costUsd ?? null,
          headline: callHeadline(call.language, seconds),
          timing,
        }) ?? call.record;
      if (active === call) active = undefined;
      for (const { reply } of call.outbox.splice(0)) {
        // A turn not yet `notified` pushes by itself now the call is over.
        if (reply === undefined || memoStore.getMemo(reply)?.state !== "notified") continue;
        if (deps.pushReply) track(call, deps.pushReply(reply));
      }
      log("call.ended", {
        call_id: record.id,
        reason,
        seconds: Math.round(seconds),
        ...(timing && {
          talk_overs: timing.talkOvers,
          overlap_ms: timing.overlapMs,
          answer_ms: timing.answers.map(({ ms }) => ms ?? "none").join(","),
        }),
      });
      announce(call, record);
      void nameCall(record.id);
      return record;
    })();
    lingering.add(call.ending);
    void call.ending.finally(() => lingering.delete(call.ending as Promise<CallRecord>));
    return call.ending;
  };

  const onEvent = (call: Active, event: LiveEvent) => {
    if (call.backlog) {
      call.backlog.push(event);
      return;
    }
    switch (event.type) {
      case "session.input_transcript.delta":
        hear(call, "owner", event);
        return;
      case "session.output_transcript.delta":
        hear(call, "voice", event);
        return;
      case "session.commentary.appended":
        call.timing.commentaryAcked(spanOf(event));
        return;
      case "session.delegation.created":
        delegate(call, event);
        return;
      case "session.closed": {
        const account = event["agw"] as { reason?: string } | undefined;
        const usage = event["usage"] as { seconds?: unknown } | undefined;
        void finish(
          call,
          reasonOf(account?.reason ?? "provider"),
          typeof usage?.seconds === "number" ? usage.seconds : undefined,
        );
        return;
      }
      case "error":
        log("call.provider_error", { call_id: call.record.id });
        return;
      default:
    }
  };

  const start: CallService["start"] = async (params) => {
    const live = configured(door, "calls");
    if (active || starting) {
      const since = active ? ` since ${active.record.startedAt}` : "";
      throw new MemoError("conflict", `a call is already running${since}: end it first`);
    }
    starting = true;
    try {
      if ((params.offer === undefined) === (params.websocket !== true)) {
        throw new MemoError(
          "bad_request",
          "send exactly one of offer (an SDP offer) and transport",
        );
      }
      const language = languageOf(params.language);
      const thread =
        params.conversationId === undefined ? null : memos.getThread(params.conversationId);
      if (thread && thread.thread.kind === "transcript") {
        throw new MemoError("conflict", "a transcript cannot be continued by a call");
      }
      const warmedUp = warmHermes();
      const instructions = sessionInstructions({
        language,
        agenda: await agendaBlock(language),
        pins: pinsContext({ pins: pins?.list() ?? [], now: now(), language }),
        messages: thread ? messagesContext(thread.messages, language) : "",
      });
      const transport: LiveTransport =
        params.offer === undefined ? { type: "websocket" } : { type: "webrtc", sdp: params.offer };
      let session: LiveSession;
      try {
        session = await live.create({ transport, instructions });
      } catch (err) {
        return mapDoorError(err);
      }

      const id = newId();
      let markOver: () => void = () => undefined;
      const over = new Promise<"ended">((resolve) => {
        markOver = () => resolve("ended");
      });
      const call: Active = {
        record: {
          id,
          conversationId: params.conversationId ?? id,
          device: params.device,
          language,
          state: "live",
          startedAt: iso(),
          endedAt: null,
          seconds: null,
          reason: null,
        },
        language,
        sessionId: session.id,
        sideband: null,
        backlog: [],
        side: null,
        run: "",
        heard: "",
        heardAt: Number.NEGATIVE_INFINITY,
        heardFrom: Number.NEGATIVE_INFINITY,
        heardEnd: null,
        timing: createCallTimer(),
        tail: "",
        outbox: [],
        releasing: false,
        answered: 0,
        delegating: false,
        flushTimer: undefined,
        queue: [],
        running: false,
        waiting: null,
        tasks: 0,
        activity: null,
        lastProgressAt: 0,
        lastProgress: "",
        timers: new Set(),
        settling: new Set(),
        ending: null,
        over,
        markOver,
      };
      const abandon = (err: unknown): never => {
        call.sideband?.close();
        closeQuietly(session.id);
        if (err instanceof LiveDoorError) return mapDoorError(err);
        throw err;
      };
      try {
        call.sideband = await live.attach(session, {
          onEvent: (event) => onEvent(call, event),
          onClose: () => {
            if (!call.ending && !call.backlog) void finish(call, "sideband_lost");
            else if (call.backlog) call.backlog.push({ type: "sideband.closed" });
          },
        });
      } catch (err) {
        return abandon(err);
      }
      try {
        call.record = store.begin({
          id,
          device: params.device,
          language,
          threadId: params.conversationId ?? null,
          title: callTitle(language),
          headline: callHeadline(language, null),
          sessionId: session.id,
          warmUp: warmedUp !== undefined,
          at: call.record.startedAt,
        });
      } catch (err) {
        return abandon(err);
      }
      if (warmedUp) {
        track(
          call,
          warmedUp.then((costUsd) => store.settleWarmUp(id, costUsd)),
        );
      }
      active = call;
      const backlog = call.backlog ?? [];
      call.backlog = null;
      for (const event of backlog) {
        if (event.type === "sideband.closed") void finish(call, "sideband_lost");
        else onEvent(call, event);
      }
      log("call.started", {
        call_id: id,
        conversation_id: call.record.conversationId,
        language,
        transport: transport.type,
        continued: params.conversationId !== undefined,
      });
      announce(call);
      return {
        record: call.record,
        answer: session.answer,
        limits: { maxSeconds: session.maxSeconds, idleSeconds: session.idleSeconds },
      };
    } finally {
      starting = false;
    }
  };

  return {
    connectable: door !== undefined,
    start,

    async end(id) {
      const record = store.get(id);
      if (!record) throw new MemoError("not_found", `call ${id} not found`);
      if (record.state === "ended") return record;
      if (active?.record.id === id) return finish(active, "client");
      // Live in the record but not in this process: a crash left it. Close it now.
      const closed = await closeStale(record, "shutdown", null);
      void nameCall(id);
      return closed;
    },

    get(id) {
      const call = store.get(id);
      if (!call) throw new MemoError("not_found", `call ${id} not found`);
      const timing = store.timing(id);
      return {
        call,
        messages: store.messages(id),
        cost: callCost(store.costs(id), now()),
        ...(timing && { timing }),
      };
    },

    liveCount: () => (active || starting ? 1 : 0),

    turns: {
      taskOf(memoId) {
        const task = store.taskOf(memoId);
        if (!task) return null;
        const call = active?.record.id === task.callId ? active : undefined;
        return { preface: task.preface, live: call !== undefined && call.ending === null };
      },
    },

    current: () => (active && !active.ending ? snapshot(active) : null),

    subscribe(listener) {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },

    async recover() {
      for (const { record, sessionId } of store.listLive()) {
        if (active?.record.id === record.id) continue;
        await closeStale(record, "shutdown", sessionId);
      }
      // The calls a drain, a crash or an unreachable summarizer left unnamed, and once those ended before titles existed.
      for (const id of store.titlePending()) await nameCall(id);
    },

    async stop() {
      stopping = true;
      warming.abort();
      if (active) await finish(active, "shutdown");
    },

    async idle() {
      const open = () => [...lingering, ...(stopping ? [] : titling)];
      for (let work = open(); work.length > 0; work = open()) await Promise.allSettled(work);
    },
  };

  /** Ends a call this process does not hold (an earlier process died): the door is asked to close, the length is the clock's. */
  async function closeStale(record: CallRecord, reason: CallReason, sessionId: string | null) {
    const closed =
      door && sessionId !== null
        ? await door.close(sessionId).catch((err: unknown) => {
            log("call.door_close_failed", { call_id: record.id, error: String(err) });
            return null;
          })
        : null;
    const seconds =
      closed?.seconds ?? Math.max(0, (now().getTime() - Date.parse(record.startedAt)) / 1000);
    const ended = store.end({
      id: record.id,
      at: iso(),
      reason,
      seconds,
      costUsd: closed?.costUsd ?? null,
      headline: callHeadline(record.language, seconds),
      // The process that heard the call is gone, and its figures with it.
      timing: null,
    });
    const result = ended ?? record;
    log("call.ended", { call_id: record.id, reason, seconds: Math.round(seconds), stale: true });
    publish({ id: record.id, state: "ended", reason: result.reason, activity: null, tasks: 0 });
    return result;
  }
}
