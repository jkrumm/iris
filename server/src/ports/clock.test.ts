import { describe, expect, it } from "bun:test";
import { fixedClock } from "./clock.js";

describe("fixedClock", () => {
  it("fixedClock never moves", () => {
    const clock = fixedClock("2026-03-04T05:06:07.000Z");
    expect(clock.now().toISOString()).toBe("2026-03-04T05:06:07.000Z");
    expect(clock.now().toISOString()).toBe("2026-03-04T05:06:07.000Z");
  });
});
