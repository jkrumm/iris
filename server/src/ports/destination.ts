import type { MemoMode, ThreadUpsert } from "../memo/memo.js";
import type { ModelCatalog, PresetRequest } from "../memo/presets.js";
import type { ToolStep } from "../memo/step-label.js";
import type { StoredImage } from "./images.js";

/** What Hermes reported for the turn beyond its reply: the ```iris block (absent or invalid = none) and the tools it used. */
export interface DeliveryMeta {
  /** `normalizeKind` of the block's `kind`; null when there was no valid block or the kind is empty. */
  kind: string | null;
  /** The block's headline (`HEADLINE_MAX` code points); null when there was no valid block or it is blank. */
  headline: string | null;
  /** Tool names of the turn, deduplicated in first-seen order and capped (`normalizeActions`). */
  actions: string[];
  /** What the agent did, step by step (`memo/step-label.ts`): the tools it ran with their title, detail, state and duration, and its own lines between them. At most `STEPS_MAX`. */
  steps: ToolStep[];
}

/**
 * Live progress of a running turn: the destination's text as it sent it (fence and all), or a step of the agent's work. A step is
 * reported when it starts and again when it is done or failed, with the same `step` number (its `tool` follows the rule of
 * `DeliveryMeta.actions`).
 */
export type DeliveryProgress =
  | { type: "text"; delta: string }
  /** `reads`: the step's tool only looks something up, so running the turn again repeats nothing. */
  | { type: "step"; step: ToolStep; reads?: true };

export interface Delivery {
  /** Where the message landed: the Hermes session id. */
  ref: string;
  /** The assistant's final answer with the ```iris block stripped; empty when the destination does not answer. */
  replyText: string;
  usage?: unknown;
  costUsd?: number;
  /** `costUsd` is a price-table estimate (`memo/pricing.ts`), not a cost the destination reported. */
  costEstimated?: boolean;
  /** The conversation the message landed in. The destination names it; `act` only persists it. */
  thread?: ThreadUpsert;
  meta?: DeliveryMeta;
  /** The owner stopped the turn: `replyText` is what had streamed up to then (may be empty). */
  stopped?: boolean;
}

/** How a turn reached Iris: the owner's pick on a memo, or `call` for a task the voice model of a live call handed over. */
export type DeliveryMode = MemoMode | "call";

export type StopResult = "stopping" | "not_running";

/** The one place a memo goes: Hermes decides what it is and acts. */
export interface Destination {
  /**
   * Hands the transcript to the destination and waits for its reply. A turn without `threadId` opens a session named after the
   * memo: `act` opens that thread before it calls, so the `thread` a delivery reports for it has the memo's id. `mode` is the owner's pick as the app sent it (the
   * destination turns `chat`, `journal` and `tab` into one hint line). `threadId` delivers into that existing session
   * instead of creating one. `onProgress` is told about the turn while it runs; a throwing callback never breaks the delivery.
   * `model` is what the turn asks for (a preset's request); absent, nothing is asked and the destination runs its own default. A
   * destination keeps the model of a conversation but not the effort: the first turn names the model, every turn the effort.
   * `switchModel` says the conversation runs on another model than `model`, which the destination then switches before the turn.
   * `images` are the pictures of this memo alone (a later turn does not repeat the earlier ones: the session keeps its history),
   * sent after the text in their order; none: the message is the plain `transcript`.
   * `openSession` says the session of `threadId` may not exist yet (a conversation that began with posts): it is created, an
   * existing one is fine, and the turn names the model like a first turn. `preface` goes in front of the message's text.
   */
  /** The models of the provider the destination runs on; rejects when they cannot be read. Absent: none can be listed. */
  models?(): Promise<ModelCatalog>;

  deliver(params: {
    memoId: string;
    transcript: string;
    mode: DeliveryMode;
    threadId?: string;
    model?: PresetRequest;
    switchModel?: boolean;
    images?: StoredImage[];
    openSession?: boolean;
    preface?: string;
    onProgress?: (progress: DeliveryProgress) => void;
  }): Promise<Delivery>;

  /**
   * Runs one throwaway turn like a call's, so a destination that sat idle answers the first real one sooner, and leaves
   * nothing behind. Resolves once the turn has ended, with its estimated cost when it is known; rejects when it was refused or failed. Absent: nothing to warm.
   * `signal` gives the turn up.
   */
  warmUp?(signal: AbortSignal): Promise<{ costUsd?: number }>;

  /**
   * Stops the turn running for this memo; its `deliver` then resolves with `stopped`. `not_running` when there is nothing to
   * stop yet or anymore (queued behind its thread, the run not named yet, or already over). Tools that ran stay done.
   */
  stop(memoId: string): Promise<StopResult>;
}
