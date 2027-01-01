import { createContext, useContext } from "react";
import { DEFAULT_LOCALE, type Clock } from "../payload";
import { wordsFor } from "../messages";
import type { Tone } from "../spec";

/** The reader's language and the current time, from the host payload; one value per render. */
export const FormatContext = createContext<Clock>({ locale: DEFAULT_LOCALE, now: Date.now() });
export const useFormat = (): Clock => useContext(FormatContext);

const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;
/** Beyond this distance a time is a date, not "in 3 weeks". */
const RELATIVE_DAYS = 14;

export type RelativeUnit = "second" | "minute" | "hour" | "day";

/** The signed distance of `difference` (ms, positive = future) in its largest sensible unit; `null` when it is too far for words. */
export function relativeParts(difference: number): { value: number; unit: RelativeUnit } | null {
  const sign = difference < 0 ? -1 : 1;
  const distance = Math.abs(difference);
  if (distance < MINUTE) return { value: 0, unit: "second" };
  const minutes = Math.round(distance / MINUTE);
  if (minutes < 60) return { value: sign * minutes, unit: "minute" };
  const hours = Math.round(distance / HOUR);
  if (hours < 24) return { value: sign * hours, unit: "hour" };
  const days = Math.round(distance / DAY);
  if (days <= RELATIVE_DAYS) return { value: sign * days, unit: "day" };
  return null;
}

/** An instant as words relative to `now` ("in 2 h", "vor 5 Min."; a date when it is far off) and its full form for the title. */
export function formatInstant(
  instant: string,
  { locale, now }: Clock,
): { text: string; title: string } {
  const time = Date.parse(instant);
  const title = new Intl.DateTimeFormat(locale, { dateStyle: "medium", timeStyle: "short" }).format(
    time,
  );
  const parts = relativeParts(time - now);
  const text = parts
    ? new Intl.RelativeTimeFormat(locale, { numeric: "auto", style: "short" }).format(
        parts.value,
        parts.unit,
      )
    : new Intl.DateTimeFormat(locale, { dateStyle: "medium" }).format(time);
  return { text, title };
}

const UNIT_OF = { second: "minute", minute: "minute", hour: "hour", day: "day" } as const;

/** How long until an upcoming instant, as short as a column allows ("6 Tg.", "20 Min.", "2 Std."); null once it has passed. */
export function formatDistance(instant: string, { locale, now }: Clock): string | null {
  const time = Date.parse(instant);
  if (time < now) return null;
  const parts = relativeParts(time - now);
  if (!parts) {
    return new Intl.DateTimeFormat(locale, { day: "numeric", month: "short" }).format(time);
  }
  return new Intl.NumberFormat(locale, {
    style: "unit",
    unit: UNIT_OF[parts.unit],
    unitDisplay: "short",
  }).format(parts.unit === "second" ? 0 : parts.value);
}

/** A table figure in the reader's language: 1.840,5 in German, 1,840.5 in English. A four-digit figure (a year, an id) gets no group mark. */
export function formatNumber(value: number, locale: string): string {
  return new Intl.NumberFormat(locale, { maximumFractionDigits: 20, useGrouping: "min2" }).format(
    value,
  );
}

/** The spec's tones in basalt-ui's words. */
export const PART_TONE = {
  neutral: "neutral",
  info: "info",
  success: "good",
  warning: "warn",
  danger: "bad",
} as const satisfies Record<Tone, string>;

export const toneClass = (tone: Tone | undefined): string => (tone ? `tone-${tone}` : "");

/** A time worded relative to now, the full time as title text; `label` ("resets") goes in front, unless the time has passed: a past time is never an event to come. */
export function Time({ instant, label }: { instant: string; label?: string }) {
  const clock = useFormat();
  const { text, title } = formatInstant(instant, clock);
  const upcoming = Date.parse(instant) >= clock.now;
  return (
    <>
      {label && upcoming ? `${label} ` : null}
      <time dateTime={instant} title={title}>
        {text}
      </time>
    </>
  );
}

/** A dot in the tone's colour (the nearest `tone-*` class) and the tone's word for screen readers: colour is never the only signal. */
export function ToneMark({ tone }: { tone: Tone }) {
  const { locale } = useFormat();
  return (
    <>
      <span className="dot" aria-hidden="true" />
      <span className="sr-only">{wordsFor(locale).tone[tone]}: </span>
    </>
  );
}
