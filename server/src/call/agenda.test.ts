import { describe, expect, it } from "bun:test";
import type { Appointment } from "../ports/agenda.js";
import { agendaContext, agendaDays, monthSpan } from "./agenda.js";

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

  it("lists a whole month from its first day, naming today only where it falls", () => {
    const span = monthSpan("2026-07");
    const july = [event("Visit", "2026-07-31", "2026-08-01", true)];
    const lines = agendaDays({ appointments: july, now, language: "de", timeZone, ...span }).split(
      "\n",
    );
    expect(lines[0]).toBe("Mittwoch, 1. Juli:");
    expect(lines.slice(-2)).toEqual(["Freitag, 31. Juli:", "- ganztägig Visit (Arbeit)"]);
    expect(monthSpan("2028-02").days).toBe(29);
    const march = agendaDays({
      appointments,
      now,
      language: "de",
      timeZone,
      ...monthSpan("2026-03"),
    });
    expect(march).toContain("Heute, Montag, 9. März:");
    expect(march).toContain("Morgen, Dienstag, 10. März:");
  });

  it("says how many it left out", () => {
    const text = agendaDays({ appointments, now, days: 2, language: "en", timeZone, perDay: 1 });
    expect(text).toContain("- and 2 more (delegate for those)");
  });

  it("names only the end on a later day of an event that runs past midnight", () => {
    const overnight = [
      event("Night", "2026-03-10T18:30:00+01:00", "2026-03-11T02:00:00+01:00"),
      event("Trip", "2026-03-10T09:00:00+01:00", "2026-03-12T00:00:00+01:00"),
    ];
    const text = agendaDays({ appointments: overnight, now, days: 4, language: "de", timeZone });
    expect(text.split("\n").slice(2)).toEqual([
      "Morgen, Dienstag, 10. März:",
      "- 09:00–00:00 Trip (Arbeit)",
      "- 18:30–02:00 Night (Arbeit)",
      "Mittwoch, 11. März:",
      "- ganztägig Trip (Arbeit)",
      "- bis 02:00 Night (Arbeit)",
      "Donnerstag, 12. März:",
      "- keine Termine",
    ]);
  });

  it("tells the voice when the list was read and what it answers", () => {
    const text = agendaContext({ appointments, now, language: "de", timeZone });
    expect(text).toContain("gelesen Montag, 23:30");
    expect(text).toContain("ohne zu delegieren");
  });
});
