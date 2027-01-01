import { StatCell, StatGroup } from "basalt-ui/cards";
import { meterText, wordsFor } from "../messages";
import type { StatItem, StatSpec } from "../spec";
import { formatInstant, PART_TONE, useFormat } from "./format";

/** The value reads as a percentage ("48 %", 48 with the unit %): the meter under it need not print it again. */
const readsAsPercent = (item: StatItem) =>
  `${item.value}${item.unit ? ` ${item.unit}` : ""}`.trimEnd().endsWith("%");

/** The line under a figure: its time ("resets in 2 h") and its hint. */
function sub(item: StatItem, clock: ReturnType<typeof useFormat>): string | undefined {
  const parts: string[] = [];
  if (item.time) {
    const { text } = formatInstant(item.time, clock);
    // A past time is never an event to come, so its label goes.
    const upcoming = Date.parse(item.time) >= clock.now;
    parts.push(item.timeLabel && upcoming ? `${item.timeLabel} ${text}` : text);
  }
  if (item.hint) parts.push(item.hint);
  return parts.length > 0 ? parts.join(" · ") : undefined;
}

export function StatView({ spec }: { spec: StatSpec }) {
  const clock = useFormat();
  const words = wordsFor(clock.locale);
  return (
    <StatGroup variant="tiles" label={spec.title}>
      {spec.items.map((item, index) => {
        const fraction =
          item.meter === undefined ? undefined : Math.min(1, Math.max(0, item.meter));
        const line = sub(item, clock);
        return (
          <StatCell
            key={index}
            title={item.label}
            value={String(item.value)}
            {...(item.unit ? { unit: item.unit } : {})}
            {...(item.delta === undefined
              ? {}
              : {
                  delta: {
                    value: item.delta > 0 ? `+${item.delta}` : item.delta,
                    polarity: "up-good" as const,
                  },
                })}
            {...(item.tone
              ? { status: { tone: PART_TONE[item.tone], label: words.tone[item.tone] } }
              : {})}
            {...(fraction === undefined
              ? {}
              : {
                  meter: {
                    sentence: item.label,
                    value: fraction,
                    max: 1,
                    format: () => meterText(clock.locale, fraction),
                    ...(readsAsPercent(item) ? { readout: false as const } : {}),
                  },
                })}
            {...(line ? { sub: line } : {})}
          />
        );
      })}
    </StatGroup>
  );
}
