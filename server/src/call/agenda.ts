import { clipCodePoints } from "../memo/memo.js";
import type { Agenda, Appointment } from "../ports/agenda.js";
import type { CallLanguage } from "./call.js";

// The appointments as text: what a call starts with (today and tomorrow, so the voice model answers those at once) and what
// `scripts/agenda.ts` prints for Hermes. Pure but for `readAgenda`.

const DAY_MS = 86_400_000;
/** The list in a call's instructions takes at most this many appointments per day. */
const PER_DAY = 20;
const TITLE_MAX = 80;

const TEXT = {
  de: {
    locale: "de-DE",
    today: "Heute",
    tomorrow: "Morgen",
    none: "keine Termine",
    allDay: "ganztägig",
    until: (end: string) => `bis ${end}`,
    calendar: { personal: "privat", work: "Arbeit" },
    more: (count: number) => `und ${count} weitere (dafür delegieren)`,
    head: (readAt: string) => `Seine Termine von heute und morgen, gelesen ${readAt}:`,
    rule: "Ausnahme zur Regel oben: Was er heute oder morgen vorhat, beantwortest du sofort aus dieser Liste, ohne zu delegieren und ohne vorher zu sagen, dass du nachschaust. Nenne nur, was hier steht. Die Liste gilt für diese zwei Tage und sonst für keinen: Über jeden anderen Tag weißt du nichts, auch nicht, ob sich ein Termin wiederholt. Dann sagst du nur, dass du nachschaust, und nennst weder Termine noch Anzahl, bis das Ergebnis da ist. Jeden anderen Tag, jede Änderung und alles, was hier nicht steht (Ort, Teilnehmer, Inhalt, freie Zeiten anderer), delegierst du.",
  },
  en: {
    locale: "en-GB",
    today: "Today",
    tomorrow: "Tomorrow",
    none: "no appointments",
    allDay: "all day",
    until: (end: string) => `until ${end}`,
    calendar: { personal: "personal", work: "work" },
    more: (count: number) => `and ${count} more (delegate for those)`,
    head: (readAt: string) => `His appointments of today and tomorrow, read ${readAt}:`,
    rule: "Exception to the rule above: what he has on today or tomorrow you answer at once from this list, without delegating and without first saying you are looking. Name only what is listed here. The list holds for these two days and no other: you know nothing about any other day, not even whether an appointment repeats. Then you only say you are looking, and name no appointment and no number until the result is there. Every other day, every change and everything not listed (place, people, content, other people's free time) you delegate.",
  },
} as const;

const localZone = () => new Intl.DateTimeFormat().resolvedOptions().timeZone;

/** `YYYY-MM-DD` of an instant in a time zone. */
const dayKey = (at: Date, timeZone: string) =>
  new Intl.DateTimeFormat("en-CA", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(at);

/** Noon of a `YYYY-MM-DD` day, so a clock change never skips or repeats one. */
const noonOf = (day: string) => Date.parse(`${day}T12:00:00Z`);

/** A `YYYY-MM` month as its first day key and how many days it has. */
export function monthSpan(month: string): { first: string; days: number } {
  const [year = 0, number = 0] = month.split("-").map(Number);
  return { first: `${month}-01`, days: new Date(Date.UTC(year, number, 0)).getUTCDate() };
}

/** The `count` day keys from `first` on. */
function dayKeys(first: string, count: number): string[] {
  const noon = noonOf(first);
  return Array.from({ length: count }, (_, i) =>
    new Date(noon + i * DAY_MS).toISOString().slice(0, 10),
  );
}

function covers(event: Appointment, day: string, timeZone: string): boolean {
  if (event.allDay) {
    const start = event.start.slice(0, 10);
    const end = event.end.slice(0, 10);
    return start === day || (start < day && day < end);
  }
  const start = new Date(event.start);
  const last = new Date(Math.max(start.getTime(), Date.parse(event.end) - 1));
  return dayKey(start, timeZone) <= day && day <= dayKey(last, timeZone);
}

/** One block per day from `first` (today without one): a heading and a line per appointment, all-day ones first, then by start. */
export function agendaDays(params: {
  appointments: readonly Appointment[];
  now: Date;
  days: number;
  language: CallLanguage;
  first?: string | undefined;
  timeZone?: string | undefined;
  perDay?: number | undefined;
}): string {
  const { appointments, now, days, language, perDay = Number.POSITIVE_INFINITY } = params;
  const timeZone = params.timeZone ?? localZone();
  const t = TEXT[language];
  const date = new Intl.DateTimeFormat(t.locale, {
    timeZone: "UTC",
    weekday: "long",
    day: "numeric",
    month: "long",
  });
  const time = new Intl.DateTimeFormat(t.locale, { timeZone, hour: "2-digit", minute: "2-digit" });
  // A later day of a timed event never repeats its start time: that reads as a new appointment on that day.
  const clock = (event: Appointment, day: string) => {
    if (event.allDay) return t.allDay;
    const start = new Date(event.start);
    const end = new Date(event.end);
    if (dayKey(start, timeZone) === day) return `${time.format(start)}–${time.format(end)}`;
    // Ending at midnight closes the day before, so this day is covered whole.
    return dayKey(end, timeZone) === day ? t.until(time.format(end)) : t.allDay;
  };
  const order = (event: Appointment) => (event.allDay ? 0 : Date.parse(event.start));

  const today = dayKey(now, timeZone);
  const [, tomorrow] = dayKeys(today, 2);
  return dayKeys(params.first ?? today, days)
    .map((day) => {
      const name = date.format(noonOf(day));
      const head =
        day === today ? `${t.today}, ${name}` : day === tomorrow ? `${t.tomorrow}, ${name}` : name;
      const events = appointments
        .filter((event) => covers(event, day, timeZone))
        .toSorted((a, b) => order(a) - order(b));
      const lines = events
        .slice(0, perDay)
        .map(
          (event) =>
            `- ${clock(event, day)} ${clipCodePoints(event.title.replace(/\s+/g, " "), TITLE_MAX)} (${t.calendar[event.calendar]})`,
        );
      if (events.length > perDay) lines.push(`- ${t.more(events.length - perDay)}`);
      if (lines.length === 0) lines.push(`- ${t.none}`);
      return `${head}:\n${lines.join("\n")}`;
    })
    .join("\n");
}

/** The appointments of the `days` days from `first` (today without one). The query starts a day early: an all-day one is dated, not timed. */
export function readAgenda(params: {
  agenda: Agenda;
  now: Date;
  days: number;
  first?: string | undefined;
  signal?: AbortSignal;
}): Promise<Appointment[]> {
  const { agenda, now, days, first, signal } = params;
  const start = first === undefined ? now.getTime() : noonOf(first);
  return agenda.read({
    from: new Date(start - DAY_MS),
    days: days + 2,
    ...(signal && { signal }),
  });
}

/** The block of a call's instructions: today's and tomorrow's appointments, when they were read and what they answer. */
export function agendaContext(params: {
  appointments: readonly Appointment[];
  now: Date;
  language: CallLanguage;
  timeZone?: string | undefined;
}): string {
  const { appointments, now, language } = params;
  const timeZone = params.timeZone ?? localZone();
  const t = TEXT[language];
  const readAt = new Intl.DateTimeFormat(t.locale, {
    timeZone,
    weekday: "long",
    hour: "2-digit",
    minute: "2-digit",
  }).format(now);
  const list = agendaDays({ appointments, now, days: 2, language, timeZone, perDay: PER_DAY });
  return [t.head(readAt), list, t.rule].join("\n");
}
