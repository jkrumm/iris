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

export const toneClass = (tone: Tone | undefined): string => (tone ? `tone-${tone}` : "");

/** A time worded relative to now, the full time as title text; `label` ("resets") goes in front. */
export function Time({ instant, label }: { instant: string; label?: string }) {
  const { text, title } = formatInstant(instant, useFormat());
  return (
    <>
      {label ? `${label} ` : null}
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
