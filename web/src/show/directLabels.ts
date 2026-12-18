/** Dash patterns that tell the lines of one chart apart without colour: solid first, then four more. */
const DASHES: number[][] = [[], [7, 4], [2, 3], [8, 3, 2, 3], [12, 4]];

/** The dash of the series at `index`; a chart of more series than patterns repeats them. */
export const dashFor = (index: number): number[] => DASHES[index % DASHES.length] ?? [];

/** A series line is labelled at its last point: the name, the y of that point, no colour needed to read it. */
export type EndLabel = { text: string; y: number };

/**
 * Moves labels apart so no two are closer than `gap` and all stay inside [`top`, `bottom`].
 * Returns the y of each label in the order given. Labels keep their vertical order.
 */
export function spreadLabels(input: {
  ys: number[];
  gap: number;
  top: number;
  bottom: number;
}): number[] {
  const { ys, gap, top, bottom } = input;
  const order = ys.map((_, index) => index).toSorted((a, b) => (ys[a] ?? 0) - (ys[b] ?? 0));
  const placed = order.map((index) => Math.min(Math.max(ys[index] ?? 0, top), bottom));
  for (let i = 1; i < placed.length; i += 1) {
    placed[i] = Math.max(placed[i] ?? 0, (placed[i - 1] ?? 0) + gap);
  }
  // Pushed past the bottom: shift the stack up, keeping the gaps.
  for (let i = placed.length - 1; i >= 0; i -= 1) {
    const limit = i === placed.length - 1 ? bottom : (placed[i + 1] ?? bottom) - gap;
    placed[i] = Math.min(placed[i] ?? 0, limit);
  }
  const result = Array.from({ length: ys.length }, () => 0);
  order.forEach((index, rank) => {
    result[index] = placed[rank] ?? 0;
  });
  return result;
}

/** `text` cut with an ellipsis to the longest prefix that `measure` says fits in `width`. */
export function fitLabel(input: {
  text: string;
  width: number;
  measure: (text: string) => number;
}): string {
  const { text, width, measure } = input;
  if (measure(text) <= width) return text;
  let end = text.length;
  while (end > 1 && measure(`${text.slice(0, end)}…`) > width) end -= 1;
  return `${text.slice(0, end)}…`;
}
