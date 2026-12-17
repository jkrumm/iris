const MINUTE = 60_000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

/** Below this span the labels are hours, above `WEEKDAY_SPAN` they are dates; between, one weekday per day. */
const HOURS_SPAN = 2 * DAY;
const WEEKDAY_SPAN = 14 * DAY;
/** Below this span the labels may be minutes. */
const MINUTES_SPAN = 3 * HOUR;

/** What the y axis and its unit title take of the chart's width; the labels share the rest. */
const Y_AXIS_PX = 56;
/** An estimate of a 12 px label's width per character (digits and capitals are the widest) and the air kept between two labels. */
const CHAR_PX = 7.2;
const GAP_PX = 12;

export type AxisTick = { value: number; label: string };

type Unit = "minute" | "hour" | "day";
type Format = "time" | "weekday" | "date";
type Step = { unit: Unit; step: number; format: Format };

const steps = (unit: Unit, format: Format, list: number[]): Step[] =>
  list.map((step) => ({ unit, step, format }));

const MINUTE_STEPS = steps("minute", "time", [5, 10, 15, 30]);
const HOUR_STEPS = steps("hour", "time", [1, 2, 3, 6, 12]);
const WEEKDAY_STEPS = steps("day", "weekday", [1, 2]);
const DATE_STEPS = steps("day", "date", [1, 2, 3, 7, 14, 28, 56, 91, 182, 365]);

/** The steps to try for a span, finest first: the first one whose labels keep apart wins. */
function candidates(span: number): Step[] {
  if (span < HOURS_SPAN) {
    return [
      ...(span < MINUTES_SPAN ? MINUTE_STEPS : []),
      ...HOUR_STEPS,
      ...WEEKDAY_STEPS,
      ...DATE_STEPS,
    ];
  }
  return span <= WEEKDAY_SPAN ? [...WEEKDAY_STEPS, ...DATE_STEPS] : DATE_STEPS;
}

const formatters = new Map<string, Intl.DateTimeFormat>();
function formatter(key: string, locale: string, options: Intl.DateTimeFormatOptions) {
  const id = `${key}|${locale}|${options.timeZone ?? ""}`;
  let found = formatters.get(id);
  if (!found) {
    found = new Intl.DateTimeFormat(locale, options);
    formatters.set(id, found);
  }
  return found;
}

type Zone = { timeZone: string | undefined };

/** The calendar fields of an instant in the zone (the reader's own when `timeZone` is undefined). */
function fields(ms: number, { timeZone }: Zone) {
  const parts = formatter("fields", "en-US", {
    timeZone,
    hourCycle: "h23",
    year: "numeric",
    month: "numeric",
    day: "numeric",
    hour: "numeric",
    minute: "numeric",
    second: "numeric",
  }).formatToParts(ms);
  const get = (type: string) => Number(parts.find((part) => part.type === type)?.value);
  return {
    year: get("year"),
    month: get("month"),
    day: get("day"),
    asUtc: Date.UTC(
      get("year"),
      get("month") - 1,
      get("day"),
      get("hour"),
      get("minute"),
      get("second"),
    ),
  };
}

const offsetAt = (ms: number, zone: Zone) => fields(ms, zone).asUtc - Math.floor(ms / 1000) * 1000;

/** The instant the calendar day `year-month-day` starts at in the zone. */
function midnight(year: number, month: number, day: number, zone: Zone): number {
  const guess = Date.UTC(year, month - 1, day);
  const first = guess - offsetAt(guess, zone);
  return guess - offsetAt(first, zone);
}

const dayStart = (ms: number, zone: Zone) => {
  const { year, month, day } = fields(ms, zone);
  return midnight(year, month, day, zone);
};

/** The instants a step falls on between `from` and `to`, on the zone's own clock (midnights, full hours). */
function ticksOf({ unit, step }: Step, from: number, to: number, zone: Zone): number[] {
  const out: number[] = [];
  if (unit !== "day") {
    const size = step * (unit === "hour" ? HOUR : MINUTE);
    const start = dayStart(from, zone);
    for (let t = start + Math.ceil((from - start) / size) * size; t <= to; t += size) out.push(t);
    return out;
  }
  const first = fields(from, zone);
  let date = new Date(Date.UTC(first.year, first.month - 1, first.day));
  // Weeks start on Monday.
  const weekly = step % 7 === 0;
  while (midnight(date.getUTCFullYear(), date.getUTCMonth() + 1, date.getUTCDate(), zone) < from) {
    date = new Date(date.getTime() + DAY);
  }
  if (weekly) {
    while (date.getUTCDay() !== 1) date = new Date(date.getTime() + DAY);
  }
  for (; ; date = new Date(date.getTime() + step * DAY)) {
    const t = midnight(date.getUTCFullYear(), date.getUTCMonth() + 1, date.getUTCDate(), zone);
    if (t > to) return out;
    out.push(t);
  }
}

function labeller(step: Step, locale: string, zone: Zone): (ms: number) => string {
  const { timeZone } = zone;
  const clock = formatter("clock", locale, {
    timeZone,
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  });
  const weekday = formatter("weekday", locale, { timeZone, weekday: "short" });
  const date = formatter("date", locale, { timeZone, day: "numeric", month: "short" });
  const day = (ms: number) => weekday.format(ms).replace(/\.$/, "");
  if (step.format === "weekday") return day;
  if (step.format === "date") return (ms) => date.format(ms);
  // Midnight carries the day, so a span over two days reads without a date.
  return (ms) => (ms === dayStart(ms, zone) ? day(ms) : clock.format(ms));
}

/**
 * The labelled ticks of a time axis from `from` to `to` (epoch ms) on a chart `width` px wide: one tick per day (its weekday) for
 * spans of two to fourteen days, full hours below two days, dates (`10. Dec.`) above, in the reader's language and zone. The
 * finest step whose labels keep apart wins, so no two labels touch.
 */
export function timeAxis({
  from,
  to,
  width,
  locale,
  timeZone,
}: {
  from: number;
  to: number;
  width: number;
  locale: string;
  timeZone?: string;
}): AxisTick[] {
  if (!(to > from)) return [];
  const zone = { timeZone };
  const plot = Math.max(1, width - Y_AXIS_PX);
  let last: AxisTick[] = [];
  for (const step of candidates(to - from)) {
    const label = labeller(step, locale, zone);
    last = ticksOf(step, from, to, zone).map((value) => ({ value, label: label(value) }));
    const widest = Math.max(0, ...last.map((tick) => tick.label.length)) * CHAR_PX + GAP_PX;
    const gap = Math.min(
      Infinity,
      ...last.slice(1).map((tick, i) => tick.value - (last[i]?.value ?? 0)),
    );
    if ((gap / (to - from)) * plot >= widest) return last;
  }
  return last;
}
