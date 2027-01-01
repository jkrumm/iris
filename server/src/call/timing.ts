/** What a call records about itself: how calm it was (the voice over the caller) and how long a task's result took. No speech is kept. */
export interface CallTiming {
  /** How often the voice began while the caller was speaking, or in a pause of his turn he then went on from. */
  talkOvers: number;
  /** The milliseconds both spoke. */
  overlapMs: number;
  /** Per Hermes task: from his last word to the first word of its result; null when the result was never said. */
  answers: { memoId: string; ms: number | null }[];
}

/** A stretch on the session's own clock (`start_ms`/`end_ms` of the provider's events). */
export interface Span {
  start: number;
  end: number;
}

/** The span of a provider event; null when it carries none. */
export const spanOf = (event: Record<string, unknown>): Span | null => {
  const { start_ms: start, end_ms: end } = event;
  return typeof start === "number" && typeof end === "number" ? { start, end } : null;
};

/** Transcript stretches closer than this are one utterance: the provider leaves gaps between the words of a sentence. */
const GAP_MS = 600;
/** The voice begins anew after this much quiet of its own. */
const VOICE_GAP_MS = 1_000;
/** The caller who goes on within this long had not finished his turn. */
const PAUSE_MS = 2_000;
/**
 * The provider's times put his words late and the voice's early: a quick answer to a finished turn "begins" up to 1.2 s before
 * his last word "ends", though it is heard after him. Only where his words go on longer than this after the voice began did the
 * two sound at once; the audible talk-overs measured went on 2 s and more.
 */
const GOES_ON_MS = 1_500;

const joined = (spans: readonly Span[], gap: number): Span[] => {
  const out: Span[] = [];
  for (const span of spans.toSorted((a, b) => a.start - b.start)) {
    const last = out.at(-1);
    if (last && span.start - last.end <= gap) last.end = Math.max(last.end, span.end);
    else out.push({ ...span });
  }
  return out;
};

/** Whether he spoke on under the voice: `turn` is a stretch of his with the pauses he went on from. */
const over = (turn: Span, voice: Span) =>
  voice.start < turn.end && turn.end - Math.max(voice.start, turn.start) > GOES_ON_MS;

const talkOversIn = (owner: readonly Span[], voice: readonly Span[]) => {
  const turns = joined(owner, PAUSE_MS);
  return joined(voice, VOICE_GAP_MS).filter((said) =>
    turns.some((turn) => said.start >= turn.start && over(turn, said)),
  ).length;
};

const overlapIn = (owner: readonly Span[], voice: readonly Span[]) => {
  const words = joined(owner, GAP_MS);
  const turns = joined(owner, PAUSE_MS);
  let ms = 0;
  for (const said of joined(voice, GAP_MS)) {
    for (const turn of turns.filter((t) => over(t, said))) {
      for (const word of words.filter((w) => w.start >= turn.start && w.end <= turn.end)) {
        ms += Math.max(0, Math.min(said.end, word.end) - Math.max(said.start, word.start));
      }
    }
  }
  return ms;
};

/**
 * Collects one call's timing from the sideband. A result's first word is the voice's first after the provider has acknowledged
 * the commentary that carried it, so a filler still being spoken is not taken for it.
 */
export function createCallTimer() {
  const spans: Record<"owner" | "voice", Span[]> = { owner: [], voice: [] };
  /** A transcript came without times: every figure would be a guess. */
  let untimed = false;
  const tasks = new Map<string, { lastWord: number | null; answered: number | null }>();
  /** The commentaries sent and not yet acknowledged, in order: the task each one answers, null for any other. */
  const sent: (string | null)[] = [];
  /** The results acknowledged and not yet spoken. */
  let due: { memoId: string; from: number }[] = [];

  return {
    spoke(side: "owner" | "voice", span: Span | null) {
      if (!span) {
        untimed = true;
        return;
      }
      spans[side].push(span);
      if (side !== "voice") return;
      due = due.filter(({ memoId, from }) => {
        if (span.start < from) return true;
        const task = tasks.get(memoId);
        if (task) task.answered = span.start;
        return false;
      });
    },
    task(memoId: string, lastWord: number | null) {
      tasks.set(memoId, { lastWord, answered: null });
    },
    /** The task was joined into another: it has no result of its own. */
    drop(memoId: string) {
      tasks.delete(memoId);
    },
    commentarySent(memoId: string | null) {
      sent.push(memoId);
    },
    commentaryAcked(span: Span | null) {
      const memoId = sent.shift();
      if (!memoId || !span) return;
      // The result's first word can arrive just before the acknowledgement of its commentary.
      const first = spans.voice.find(({ start }) => start >= span.start);
      const task = tasks.get(memoId);
      if (first && task) task.answered = first.start;
      else due.push({ memoId, from: span.start });
    },
    /** Null when the call's transcripts cannot be timed (none at all, or one without times). */
    figures(): CallTiming | null {
      if (untimed || spans.owner.length + spans.voice.length === 0) return null;
      return {
        talkOvers: talkOversIn(spans.owner, spans.voice),
        overlapMs: overlapIn(spans.owner, spans.voice),
        answers: Array.from(tasks, ([memoId, { lastWord, answered }]) => ({
          memoId,
          ms:
            lastWord === null || answered === null || answered < lastWord
              ? null
              : answered - lastWord,
        })),
      };
    },
  };
}
