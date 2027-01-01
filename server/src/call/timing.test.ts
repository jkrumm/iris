import { describe, expect, test } from "bun:test";
import { createCallTimer } from "./timing.js";

/** Made-up deltas in the provider's shape: 200 ms slots, his words placed late and the voice's early. */
const replay = (deltas: readonly ["owner" | "voice", number, number][]) => {
  const timer = createCallTimer();
  for (const [side, start, end] of deltas) timer.spoke(side, { start, end });
  return timer.figures();
};

describe("call timing", () => {
  test("a quick answer to a short greeting is no talk-over", () => {
    const figures = replay([
      ["owner", 1600, 1800], // Hallo.
      ["owner", 2400, 2600], // Wie
      ["owner", 3400, 3600], // geht's?
      ["voice", 2400, 2600], // Gut,
      ["voice", 2600, 4800], // danke!
      ["owner", 14800, 15200], // Wie spät
      ["owner", 16000, 18200], // ist es denn gerade?
      ["voice", 17800, 18800], // Zehn Uhr.
    ]);
    expect(figures).toMatchObject({ talkOvers: 0, overlapMs: 0 });
  });

  test("a voice that begins while he talks on is one", () => {
    const figures = replay([
      ["owner", 1000, 2000],
      ["owner", 2200, 4000],
      ["voice", 2000, 3000],
    ]);
    expect(figures).toMatchObject({ talkOvers: 1, overlapMs: 1000 });
  });

  test("a voice in a pause he goes on from is one", () => {
    const figures = replay([
      ["owner", 1000, 2000],
      ["voice", 2600, 3000],
      ["owner", 3400, 5000],
    ]);
    expect(figures?.talkOvers).toBe(1);
  });

  test("him cutting into a long answer counts what both said", () => {
    const figures = replay([
      ["voice", 1000, 8000],
      ["owner", 3000, 5600],
    ]);
    expect(figures).toMatchObject({ talkOvers: 0, overlapMs: 2600 });
  });
});
