import type { Tone } from "../spec";
import { cssVar } from "../theme";

/** Series order: accent first, then the status colors, then the neutrals. Eight distinct entries. */
const SERIES_TOKENS: [name: string, fallback: string][] = [
  ["--iris-accent", "#4374a6"],
  ["--iris-status-good", "#2c7549"],
  ["--iris-status-warn", "#8f5c00"],
  ["--iris-status-bad", "#b43f3d"],
  ["--iris-status-neutral", "#71717a"],
  ["--iris-status-excellent", "#29a634"],
  ["--iris-faint", "#656569"],
  ["--iris-ink-2", "#404043"],
];

/** The colour a tone has everywhere on the page (the `.tone-*` classes), for the canvas of a chart. */
const TONE_TOKENS: Record<Tone, [name: string, fallback: string]> = {
  neutral: ["--iris-status-neutral", "#71717a"],
  info: ["--iris-accent", "#4374a6"],
  success: ["--iris-status-good", "#2c7549"],
  warning: ["--iris-status-warn", "#8f5c00"],
  danger: ["--iris-status-bad", "#b43f3d"],
};

export const toneColor = (tone: Tone): string => cssVar(...TONE_TOKENS[tone]);

/** Reads the series colors from the current token values (call on render and on a scheme change). */
export const seriesColors = (): string[] =>
  SERIES_TOKENS.map(([name, fallback]) => cssVar(name, fallback));

/** `rgb(r, g, b)` / `rgba(...)` with another alpha; any other notation is returned as is. */
export function withAlpha(color: string, alpha: number): string {
  const match = /^rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)/.exec(color);
  return match ? `rgba(${match[1]}, ${match[2]}, ${match[3]}, ${alpha})` : color;
}
