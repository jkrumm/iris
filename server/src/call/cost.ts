/**
 * What a call cost, derived at read and never stored: the voice (the door's account, written to the call when it ends), the warm-up
 * turn its start sent (written when that turn ends) and each Hermes turn the call started (the `act` and `summarize` costs of its
 * memo's steps). A turn may end after the call, so the total is read when it is asked for, not when the call ends.
 *
 * Every part is known, still to come, or settled as unknown (it will never be reported and counts as zero). The total is complete once
 * nothing is still to come.
 */

/**
 * How long a report that follows its work may take: the summary that lands after its step (`StepResult.late`) and the warm-up turn
 * that outlives a short call. Past it the part counts as unknown; one that still lands is read like any other.
 */
export const REPORT_GRACE_MS = 60_000;

/** One priced step of a turn as the store reads it. */
export interface TurnStepCost {
  step: string;
  status: string;
  costUsd: number | null;
  finishedAt: string | null;
}

/** The steps a turn's cost is made of: the Hermes turn and the summary that names it. */
export const PRICED_STEPS = ["act", "summarize"] as const;

/** A Hermes turn of a call: its memo's state (empty when the memo is purged) and its priced steps that have started. */
export interface TurnCost {
  memoId: string;
  memoState: string;
  steps: TurnStepCost[];
  /** What the priced steps a retry replaced had spent; `unknown` when one of them never reported its cost. */
  retried: { usd: number; unknown: boolean };
}

/** What the store holds of a call's cost. */
export interface CallCostInput {
  /** Null while the call is live. */
  endedAt: string | null;
  voiceUsd: number | null;
  /** Null: the start sent no warm-up turn. */
  warmUp: { done: boolean; costUsd: number | null } | null;
  turns: readonly TurnCost[];
}

/** One turn's share: what is known of it, whether it is still running and whether a part of it will never be known. */
export interface TurnShare {
  usd: number;
  pending: boolean;
  unknown: boolean;
}

const settled = (usd: number, unknown = false): TurnShare => ({ usd, pending: false, unknown });

const within = (since: string | null, now: Date) =>
  since !== null && now.getTime() - Date.parse(since) < REPORT_GRACE_MS;

/**
 * A turn's share of the call's cost. It is pending until its memo is `notified` or `failed` (the pipeline is over) and adds nothing
 * until then. Then each priced step that started counts its cost; one without (a turn stopped before Hermes counted a model call, a
 * failed step, a model with no rate) counts zero and makes the share unknown. A step that never started spent nothing. What earlier
 * attempts spent (`retried`) counts at once, and stays unknown once it is.
 */
export function turnShare(turn: TurnCost, now: Date): TurnShare {
  // Purged: its step costs went with its memo.
  const { retried } = turn;
  const pending = { usd: retried.usd, pending: true, unknown: retried.unknown };
  if (turn.memoState === "") return settled(retried.usd, true);
  if (turn.memoState !== "notified" && turn.memoState !== "failed") return pending;
  let { usd, unknown } = retried;
  for (const step of turn.steps) {
    if (step.costUsd !== null) usd += step.costUsd;
    else if (step.step === "summarize" && step.status === "done" && within(step.finishedAt, now)) {
      return pending;
    } else unknown = true;
  }
  return settled(usd, unknown);
}

export interface CallCost {
  /** The voice's cost (the door's account): null while the call is live, or when the door reported none. */
  voiceUsd: number | null;
  /** The known cost of the Hermes turns, the warm-up among them. */
  hermesUsd: number;
  /** The voice and the known Hermes cost together; null while the call is live. */
  totalUsd: number | null;
  /** False while the call is live or a part is still to come. */
  complete: boolean;
  /** The Hermes turns the call started (the warm-up is not one). */
  turns: number;
  /** Of those, the turns whose cost is still to come. */
  incompleteTurns: number;
  /** Parts (turns, the warm-up, the voice) whose cost will never be known: the total is a lower bound while this is above zero. */
  unknownParts: number;
}

/** Costs are read in dollars to six decimals, the precision the store keeps. */
const usd = (value: number) => Math.round(value * 1e6) / 1e6;

export function callCost(input: CallCostInput, now: Date): CallCost {
  const { endedAt, voiceUsd, warmUp, turns } = input;
  let hermes = 0;
  let incomplete = 0;
  let unknown = 0;
  for (const turn of turns) {
    const share = turnShare(turn, now);
    hermes += share.usd;
    if (share.pending) incomplete += 1;
    if (share.unknown) unknown += 1;
  }
  let warming = false;
  if (warmUp) {
    if (warmUp.costUsd !== null) hermes += warmUp.costUsd;
    else if (!warmUp.done && (endedAt === null || within(endedAt, now))) warming = true;
    else unknown += 1;
  }
  const ended = endedAt !== null;
  if (ended && voiceUsd === null) unknown += 1;
  return {
    voiceUsd,
    hermesUsd: usd(hermes),
    totalUsd: ended ? usd((voiceUsd ?? 0) + hermes) : null,
    complete: ended && incomplete === 0 && !warming,
    turns: turns.length,
    incompleteTurns: incomplete,
    unknownParts: unknown,
  };
}
