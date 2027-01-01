import { describe, expect, it } from "bun:test";
import { callCost, type TurnCost, turnCostUsd } from "./cost.js";

const turn = (memoId: string, steps: TurnCost["steps"], memoState = "notified"): TurnCost => ({
  memoId,
  memoState,
  steps,
});
const done = (step: string, costUsd: number | null) => ({ step, status: "done", costUsd });

describe("turnCostUsd", () => {
  it("is the act and summarize costs of a notified turn", () => {
    expect(turnCostUsd(turn("t", [done("act", 0.2), done("summarize", 0.001)]))).toBeCloseTo(
      0.201,
      9,
    );
  });

  it("is unknown until the memo is notified", () => {
    expect(
      turnCostUsd(turn("t", [done("act", 0.2), done("summarize", 0.001)], "acted")),
    ).toBeNull();
  });

  it("is unknown when a priced step has no known cost, has not finished or has not started", () => {
    expect(turnCostUsd(turn("t", [done("act", null), done("summarize", 0.001)]))).toBeNull();
    expect(turnCostUsd(turn("t", [done("act", 0.2)]))).toBeNull();
    expect(
      turnCostUsd(
        turn("t", [{ step: "act", status: "failed", costUsd: null }, done("summarize", 0)]),
      ),
    ).toBeNull();
  });
});

describe("callCost", () => {
  it("adds the voice to the turns and says so when the call is complete", () => {
    expect(callCost(0.1075, [turn("a", [done("act", 0.2), done("summarize", 0.001)])])).toEqual({
      voiceUsd: 0.1075,
      hermesUsd: 0.201,
      totalUsd: 0.3085,
      complete: true,
      turns: 1,
      incompleteTurns: 0,
    });
  });

  it("holds the known part of the total and says it is incomplete when a turn's cost is not known", () => {
    const cost = callCost(0.1, [
      turn("a", [done("act", 0.2), done("summarize", 0.001)]),
      turn("b", [done("act", 0.05)], "acted"),
    ]);
    expect(cost).toEqual({
      voiceUsd: 0.1,
      hermesUsd: 0.201,
      totalUsd: 0.301,
      complete: false,
      turns: 2,
      incompleteTurns: 1,
    });
  });

  it("has no total while the call is live, and no turns is a zero Hermes cost", () => {
    expect(callCost(null, [])).toEqual({
      voiceUsd: null,
      hermesUsd: 0,
      totalUsd: null,
      complete: false,
      turns: 0,
      incompleteTurns: 0,
    });
  });

  it("reads the call of 30 December 2026: voice 0.1075, Hermes about 0.40, total about 0.51", () => {
    const acts = [0.275842, 0.049639, 0.017398, 0.0361, 0.015809];
    const summaries = [0.000835, 0.000873, 0.000915, 0.000874, 0.0007];
    const turns = acts.map((act, i) =>
      turn(`turn-${i}`, [done("act", act), done("summarize", summaries[i] ?? null)]),
    );
    const cost = callCost(0.1075, turns);
    expect(cost.hermesUsd).toBeCloseTo(0.398985, 6);
    expect(cost.totalUsd).toBeCloseTo(0.506485, 6);
    expect(cost.complete).toBe(true);
  });
});
