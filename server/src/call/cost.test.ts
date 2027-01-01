import { describe, expect, it } from "bun:test";
import { callCost, type CallCostInput, REPORT_GRACE_MS, type TurnCost, turnShare } from "./cost.js";

const ENDED = "2026-12-30T20:43:00.000Z";
const NOW = new Date(Date.parse(ENDED) + 10_000);
const LATER = new Date(Date.parse(ENDED) + REPORT_GRACE_MS);

const turn = (memoId: string, steps: TurnCost["steps"], memoState = "notified"): TurnCost => ({
  memoId,
  memoState,
  steps,
  retried: { usd: 0, unknown: false },
});
const step = (name: string, costUsd: number | null, status = "done") => ({
  step: name,
  status,
  costUsd,
  finishedAt: ENDED,
});
const priced = (memoId: string, act = 0.2, summary = 0.001) =>
  turn(memoId, [step("act", act), step("summarize", summary)]);
const ended = (input: Partial<CallCostInput> = {}): CallCostInput => ({
  endedAt: ENDED,
  voiceUsd: 0.1,
  warmUp: null,
  turns: [],
  ...input,
});

describe("turnShare", () => {
  it("is the act and summarize costs of a notified turn", () => {
    const share = turnShare(priced("t"), NOW);
    expect(share.usd).toBeCloseTo(0.201, 9);
    expect(share).toMatchObject({ pending: false, unknown: false });
  });

  it("is pending until the memo is notified or failed", () => {
    expect(turnShare(turn("t", [step("act", 0.2)], "acted"), NOW)).toEqual({
      usd: 0,
      pending: true,
      unknown: false,
    });
  });

  it("settles a step with no cost as zero and says it is unknown", () => {
    const stopped = turn("t", [step("act", null), step("summarize", 0.001)]);
    expect(turnShare(stopped, NOW)).toEqual({ usd: 0.001, pending: false, unknown: true });
    const failedSummary = turn("t", [step("act", 0.2), step("summarize", null, "failed")]);
    expect(turnShare(failedSummary, NOW)).toEqual({ usd: 0.2, pending: false, unknown: true });
    const failedTurn = turn("t", [step("act", null, "failed")], "failed");
    expect(turnShare(failedTurn, NOW)).toEqual({ usd: 0, pending: false, unknown: true });
  });

  it("waits a minute for the summary that lands after its step", () => {
    const landing = turn("t", [step("act", 0.2), step("summarize", null)]);
    expect(turnShare(landing, NOW).pending).toBe(true);
    expect(turnShare(landing, LATER)).toEqual({ usd: 0.2, pending: false, unknown: true });
  });

  it("knows nothing of a purged turn", () => {
    expect(turnShare(turn("t", [], ""), NOW)).toEqual({ usd: 0, pending: false, unknown: true });
  });
});

describe("callCost", () => {
  it("adds the voice, the warm-up and the turns and is then complete", () => {
    const input = ended({ warmUp: { done: true, costUsd: 0.056 }, turns: [priced("a")] });
    expect(callCost(input, NOW)).toEqual({
      voiceUsd: 0.1,
      hermesUsd: 0.257,
      totalUsd: 0.357,
      complete: true,
      turns: 1,
      incompleteTurns: 0,
      unknownParts: 0,
    });
  });

  it("is incomplete while a turn is still running", () => {
    const input = ended({ turns: [priced("a"), turn("b", [step("act", 0.05)], "acted")] });
    expect(callCost(input, NOW)).toMatchObject({
      totalUsd: 0.301,
      complete: false,
      incompleteTurns: 1,
    });
  });

  it("waits a minute past the end for the warm-up, and not at all for one that failed", () => {
    const warming = ended({ warmUp: { done: false, costUsd: null } });
    expect(callCost(warming, NOW)).toMatchObject({ complete: false, unknownParts: 0 });
    expect(callCost(warming, LATER)).toMatchObject({ complete: true, unknownParts: 1 });
    const failed = ended({ warmUp: { done: true, costUsd: null } });
    expect(callCost(failed, NOW)).toMatchObject({ complete: true, unknownParts: 1 });
  });

  it("counts a voice cost the door did not give as unknown", () => {
    expect(callCost(ended({ voiceUsd: null, turns: [priced("a")] }), NOW)).toMatchObject({
      voiceUsd: null,
      totalUsd: 0.201,
      complete: true,
      unknownParts: 1,
    });
  });

  it("has no total while the call is live, and no turns is a zero Hermes cost", () => {
    const live = ended({ endedAt: null, voiceUsd: null });
    expect(callCost(live, NOW)).toEqual({
      voiceUsd: null,
      hermesUsd: 0,
      totalUsd: null,
      complete: false,
      turns: 0,
      incompleteTurns: 0,
      unknownParts: 0,
    });
  });

  it("reads the call of 30 December 2026: voice 0.1075, Hermes about 0.40, total about 0.51", () => {
    const acts = [0.275842, 0.049639, 0.017398, 0.0361, 0.015809];
    const summaries = [0.000835, 0.000873, 0.000915, 0.000874, 0.0007];
    const turns = acts.map((act, i) => priced(`turn-${i}`, act, summaries[i]));
    const cost = callCost(ended({ voiceUsd: 0.1075, turns }), NOW);
    expect(cost.hermesUsd).toBeCloseTo(0.398985, 6);
    expect(cost.totalUsd).toBeCloseTo(0.506485, 6);
    expect(cost.complete).toBe(true);
  });
});
