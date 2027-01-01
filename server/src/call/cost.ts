/**
 * What a call cost, derived at read and never stored: the voice (the door's account, written to the call when it ends) and each Hermes
 * turn the call started (the `act` and `summarize` costs of its memo's steps). A turn may end after the call, so the total is read when
 * it is asked for, not when the call ends.
 */

/** One priced step of a turn as the store reads it. */
export interface TurnStepCost {
  step: string;
  status: string;
  costUsd: number | null;
}

/** A Hermes turn of a call: its memo's state and its priced steps (none when a step has not started). */
export interface TurnCost {
  memoId: string;
  memoState: string;
  steps: TurnStepCost[];
}

/** The steps a turn's cost is made of: the Hermes turn (`act`) and the summary that names it (`summarize`). */
const PRICED_STEPS = ["act", "summarize"] as const;

/**
 * A turn's cost in USD, or null while it is not known: its memo has not reached `notified` (the pipeline is not over), or a priced
 * step has no row, has not finished or has no known cost (a model with no rate, a summary that failed).
 */
export function turnCostUsd(turn: TurnCost): number | null {
  if (turn.memoState !== "notified") return null;
  let usd = 0;
  for (const name of PRICED_STEPS) {
    const row = turn.steps.find((step) => step.step === name);
    if (!row || row.status !== "done" || row.costUsd === null) return null;
    usd += row.costUsd;
  }
  return usd;
}

export interface CallCost {
  /** The voice's cost (the door's account): null while the call is live, or when the door reported none. */
  voiceUsd: number | null;
  /** The known cost of the Hermes turns. A turn whose cost is not known adds nothing here and makes `complete` false. */
  hermesUsd: number;
  /** The voice and the known Hermes cost together; null while the voice's cost is not known. */
  totalUsd: number | null;
  /** False while the call is live, a turn is unfinished or a turn's cost is not known. */
  complete: boolean;
  /** The Hermes turns the call started. */
  turns: number;
  /** Of those, the turns whose cost is not known yet. */
  incompleteTurns: number;
}

/** Costs are read in dollars to six decimals, the precision the store keeps. */
const usd = (value: number) => Math.round(value * 1e6) / 1e6;

export function callCost(voiceUsd: number | null, turns: readonly TurnCost[]): CallCost {
  let hermes = 0;
  let incomplete = 0;
  for (const turn of turns) {
    const cost = turnCostUsd(turn);
    if (cost === null) incomplete += 1;
    else hermes += cost;
  }
  return {
    voiceUsd,
    hermesUsd: usd(hermes),
    totalUsd: voiceUsd === null ? null : usd(voiceUsd + hermes),
    complete: voiceUsd !== null && incomplete === 0,
    turns: turns.length,
    incompleteTurns: incomplete,
  };
}
