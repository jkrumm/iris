import { describe, expect, it } from "bun:test";
import type { Appointment } from "../ports/agenda.js";
import { agendaContext, agendaDays } from "./agenda.js";

const timeZone = "Europe/Berlin";
// Tuesday 23:30 in Berlin, so "today" is not the UTC date of the evening before.
const now = new Date("2026-03-09T22:30:00Z");

const event = (title: string, start: string, end: string, allDay = false): Appointment => ({
  title,
  start,
  end,
  allDay,
  calendar: "work",
});

describe("agendaDays", () => {
  const appointments = [
    event("Late", "2026-03-10T16:00:00+01:00", "2026-03-10T17:00:00+01:00"),
    event("Early", "2026-03-10T08:00:00.000Z", "2026-03-10T08:30:00.000Z"),
    event("Holiday", "2026-03-10", "2026-03-11", true),
    event("Yesterday", "2026-03-08", "2026-03-09", true),
  ];

  it("lists each day's appointments in local time, all-day ones first", () => {
    const text = agendaDays({ appointments, now, days: 2, language: "de", timeZone });
    expect(text.split("\n")).toEqual([
      "Heute, Montag, 9. März:",
      "- keine Termine",
      "Morgen, Dienstag, 10. März:",
      "- ganztägig Holiday (Arbeit)",
      "- 09:00–09:30 Early (Arbeit)",
      "- 16:00–17:00 Late (Arbeit)",
    ]);
  });

  it("says how many it left out", () => {
    const text = agendaDays({ appointments, now, days: 2, language: "en", timeZone, perDay: 1 });
    expect(text).toContain("- and 2 more (delegate for those)");
  });

  it("tells the voice when the list was read and what it answers", () => {
    const text = agendaContext({ appointments, now, language: "de", timeZone });
    expect(text).toContain("gelesen Montag, 23:30");
    expect(text).toContain("ohne zu delegieren");
  });
});
