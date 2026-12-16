import type { Tone } from "./spec";

/** Strings the page owns that do not depend on the reader's language. */
export const messages = {
  unavailable: "This content could not be displayed.",
  emptyCell: "—",
} as const;

type Words = { yes: string; no: string; tone: Record<Tone, string> };

const en: Words = {
  yes: "Yes",
  no: "No",
  tone: {
    neutral: "Neutral",
    info: "Info",
    success: "Success",
    warning: "Warning",
    danger: "Problem",
  },
};

const de: Words = {
  yes: "Ja",
  no: "Nein",
  tone: {
    neutral: "Neutral",
    info: "Info",
    success: "Erfolg",
    warning: "Warnung",
    danger: "Problem",
  },
};

/** The words the page writes itself (a tone's name for screen readers, yes/no) in the page language; English is the fallback. */
export const wordsFor = (locale: string): Words =>
  locale.toLowerCase().split("-")[0] === "de" ? de : en;

export const meterText = (locale: string, fraction: number): string =>
  new Intl.NumberFormat(locale, { style: "percent", maximumFractionDigits: 0 }).format(fraction);
