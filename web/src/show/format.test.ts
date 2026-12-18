import { describe, expect, test } from "bun:test";
import { formatDistance, formatInstant, formatNumber, relativeParts } from "./format";

const MIN = 60_000;
const HOUR = 60 * MIN;
const DAY = 24 * HOUR;

describe("formatNumber", () => {
  test("reads in the reader's language", () => {
    expect(formatNumber(1840.5, "de")).toBe("1840,5");
    expect(formatNumber(412.25, "de")).toBe("412,25");
    expect(formatNumber(12345.5, "de")).toBe("12.345,5");
    expect(formatNumber(12345.5, "en")).toBe("12,345.5");
  });

  test("leaves a four-digit figure without a group mark", () => {
    expect(formatNumber(2026, "de")).toBe("2026");
    expect(formatNumber(2026, "en")).toBe("2026");
  });
});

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

describe("formatDistance", () => {
  const now = Date.parse("2026-12-16T18:00:00Z");
  const at = (ms: number) => new Date(now + ms).toISOString();

  test("is as short as a column allows, in the page language", () => {
    expect(formatDistance(at(6 * DAY), { locale: "de", now })).toBe("6 Tg.");
    expect(formatDistance(at(2 * HOUR + 10 * MIN), { locale: "de", now })).toContain("2");
    expect(formatDistance(at(20 * MIN), { locale: "de", now })).toContain("20");
    expect(formatDistance(at(6 * DAY), { locale: "en", now })).toMatch(/^6 d/);
  });

  test("a time that has passed has no distance, a far one is a date", () => {
    expect(formatDistance(at(-20 * MIN), { locale: "en", now })).toBeNull();
    expect(formatDistance(at(40 * DAY), { locale: "en", now })).toMatch(/^[A-Z][a-z]{2} \d{1,2}$/);
  });
});
