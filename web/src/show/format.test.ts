import { describe, expect, test } from "bun:test";
import { formatInstant, relativeParts } from "./format";

const MIN = 60_000;
const HOUR = 60 * MIN;
const DAY = 24 * HOUR;

describe("relativeParts", () => {
  test.each([
    [0, { value: 0, unit: "second" }],
    [-30_000, { value: 0, unit: "second" }],
    [5 * MIN, { value: 5, unit: "minute" }],
    [-5 * MIN, { value: -5, unit: "minute" }],
    [2 * HOUR, { value: 2, unit: "hour" }],
    [-(2 * HOUR + 20 * MIN), { value: -2, unit: "hour" }],
    [59.6 * MIN, { value: 1, unit: "hour" }],
    [3 * DAY, { value: 3, unit: "day" }],
    [-14 * DAY, { value: -14, unit: "day" }],
  ])("%d ms", (difference, expected) => {
    expect(relativeParts(difference)).toEqual(expected as ReturnType<typeof relativeParts>);
  });

  test("is null once words stop helping", () => {
    expect(relativeParts(15 * DAY)).toBeNull();
    expect(relativeParts(-60 * DAY)).toBeNull();
  });
});

describe("formatInstant", () => {
  const now = Date.parse("2026-12-16T18:00:00Z");

  test("words relative to now in the page language, the full time as title", () => {
    const en = formatInstant("2026-12-16T20:00:00Z", { locale: "en", now });
    expect(en.text).toContain("2");
    expect(en.text.toLowerCase()).toContain("in");
    expect(en.title).toContain("2026");
    const de = formatInstant("2026-12-16T17:55:00Z", { locale: "de", now });
    expect(de.text.toLowerCase()).toContain("vor");
    expect(de.text).toContain("5");
  });

  test("a far time is a date", () => {
    const far = formatInstant("2027-03-01T10:00:00Z", { locale: "en", now });
    expect(far.text).toContain("2027");
  });
});
