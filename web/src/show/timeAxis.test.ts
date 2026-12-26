import { describe, expect, test } from "bun:test";
import { timeAxis } from "./timeAxis";

const HOUR = 3_600_000;
const DAY = 24 * HOUR;
/** A Wednesday, the same clock as the harness. */
const END = Date.parse("2026-12-16T18:00:00Z");
const WIDTHS = [320, 360, 402];
const SPANS = [1, 7, 30];
const LOCALES = ["de", "en"];

/** The width a 12 px label needs, estimated per character (digits and capitals are the widest); the gap is what keeps two labels apart. */
const CHAR_PX = 7.5;
const GAP_PX = 8;
const Y_AXIS_PX = 56;

describe("timeAxis labels never touch", () => {
  for (const width of WIDTHS) {
    for (const days of SPANS) {
      for (const locale of LOCALES) {
        test(`${days} d at ${width} px in ${locale}`, () => {
          const from = END - days * DAY;
          const ticks = timeAxis({ from, to: END, width, locale, timeZone: "UTC" });
          expect(ticks.length).toBeGreaterThanOrEqual(2);
          expect(ticks.length).toBeLessThanOrEqual(8);
          const plot = width - Y_AXIS_PX;
          for (const [i, tick] of ticks.entries()) {
            expect(tick.value).toBeGreaterThanOrEqual(from);
            expect(tick.value).toBeLessThanOrEqual(END);
            const next = ticks[i + 1];
            if (!next) continue;
            const distance = ((next.value - tick.value) / (END - from)) * plot;
            const needed = Math.max(tick.label.length, next.label.length) * CHAR_PX + GAP_PX;
            expect(distance).toBeGreaterThanOrEqual(needed);
          }
        });
      }
    }
  }
});

describe("timeAxis labels", () => {
  const labels = (days: number, locale: string, timeZone = "UTC") =>
    timeAxis({ from: END - days * DAY, to: END, width: 402, locale, timeZone }).map((t) => t.label);

  test("a week is one weekday per day in the reader's language", () => {
    expect(labels(7, "de")).toEqual(["Do", "Fr", "Sa", "So", "Mo", "Di", "Mi"]);
    expect(labels(7, "en")).toEqual(["Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"]);
  });

  test("under two days the labels are full hours, midnight is the day", () => {
    const day = labels(1, "en");
    expect(day).toContain("Wed");
    expect(day.filter((label) => label !== "Wed").every((label) => /^\d\d:00$/.test(label))).toBe(
      true,
    );
    const long = labels(1.8, "de");
    expect(long).toContain("Di");
    expect(long.every((label) => /^(\d\d:00|Mo|Di|Mi)$/.test(label))).toBe(true);
  });

  test("above two weeks the labels are dates", () => {
    expect(labels(30, "en").every((label) => /^[A-Z][a-z]{2} \d{1,2}$/.test(label))).toBe(true);
    expect(labels(30, "de").every((label) => /^\d{1,2}\. \w+/.test(label))).toBe(true);
  });

  test("a fortnight is still weekdays, every other day when they would touch", () => {
    const fortnight = labels(14, "en");
    expect(fortnight.every((label) => /^[A-Z][a-z]{2}$/.test(label))).toBe(true);
    expect(new Set(fortnight).size).toBeLessThanOrEqual(7);
  });

  test("ticks sit on the reader's midnights, daylight saving included", () => {
    const from = Date.parse("2026-10-22T10:00:00Z");
    const ticks = timeAxis({
      from,
      to: from + 7 * DAY,
      width: 402,
      locale: "de",
      timeZone: "Europe/Berlin",
    });
    // Berlin leaves summer time on 2026-10-25: the midnights are 22:00Z, then 23:00Z.
    expect(ticks.map((t) => new Date(t.value).toISOString().slice(0, 16))).toEqual([
      "2026-10-22T22:00",
      "2026-10-23T22:00",
      "2026-10-24T22:00",
      "2026-10-25T23:00",
      "2026-10-26T23:00",
      "2026-10-27T23:00",
      "2026-10-28T23:00",
    ]);
  });

  const berlin = (from: string, to: string) =>
    timeAxis({
      from: Date.parse(from),
      to: Date.parse(to),
      width: 402,
      locale: "de",
      timeZone: "Europe/Berlin",
    }).map((t) => [new Date(t.value).toISOString().slice(11, 16), t.label]);

  test("hour ticks stay on the clock's grid on the day the clocks go back", () => {
    // Berlin goes from 03:00 back to 02:00 on 2026-10-25: 06:00 there is 05:00Z, not 04:00Z.
    expect(berlin("2026-10-24T20:00:00Z", "2026-10-25T21:00:00Z")).toEqual([
      ["22:00", "So"],
      ["05:00", "06:00"],
      ["11:00", "12:00"],
      ["17:00", "18:00"],
    ]);
  });

  test("the hour skipped in spring gets no tick, the one repeated in autumn one", () => {
    const labelsOf = (from: string, to: string) => berlin(from, to).map(([, label]) => label);
    expect(labelsOf("2026-03-28T23:00:00Z", "2026-03-29T04:00:00Z")).toEqual([
      "So",
      "01:00",
      "03:00",
      "04:00",
      "05:00",
      "06:00",
    ]);
    expect(labelsOf("2026-10-24T22:00:00Z", "2026-10-25T04:00:00Z")).toEqual([
      "So",
      "01:00",
      "02:00",
      "03:00",
      "04:00",
      "05:00",
    ]);
    // A span inside the second run of the repeated hour still has its marks.
    expect(labelsOf("2026-10-25T01:00:00Z", "2026-10-25T01:45:00Z")).toEqual([
      "02:00",
      "02:10",
      "02:20",
      "02:30",
      "02:40",
    ]);
  });

  test("a span from one run of the repeated hour to the other keeps its marks in order", () => {
    expect(berlin("2026-10-25T00:30:00Z", "2026-10-25T01:30:00Z")).toEqual([
      ["00:30", "02:30"],
      ["00:40", "02:40"],
      ["00:50", "02:50"],
      ["01:00", "02:00"],
      ["01:10", "02:10"],
      ["01:20", "02:20"],
    ]);
  });

  test("a span with fewer than two marks of any step gets both ends labelled", () => {
    for (const [from, to] of [
      ["18:01", "18:04"],
      ["18:03", "18:06"],
    ]) {
      expect(berlin(`2026-12-16T${from}:00Z`, `2026-12-16T${to}:00Z`).map(([at]) => at)).toEqual([
        from,
        to,
      ]);
    }
  });

  test("an empty or reversed span has no ticks", () => {
    expect(timeAxis({ from: END, to: END, width: 320, locale: "en" })).toEqual([]);
    expect(timeAxis({ from: END, to: END - DAY, width: 320, locale: "en" })).toEqual([]);
  });
});
