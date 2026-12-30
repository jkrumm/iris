import { describe, expect, it } from "bun:test";
import {
  advance,
  canRetryFrom,
  clipCodePoints,
  IllegalTransitionError,
  isResultReady,
  isOptionalStep,
  isTerminal,
  MEMO_STATES,
  mergeByTime,
  nextStep,
  normalizeActions,
  normalizeKind,
  runsAct,
  stateAfter,
  stateBefore,
  stepsFrom,
  stepsOf,
  type MemoState,
  type Step,
  type ThreadMessage,
} from "./memo.js";

describe("transition table", () => {
  const happy: [Step, MemoState, MemoState][] = [
    ["ingest", "receiving", "received"],
    ["transcribe", "received", "transcribed"],
    ["act", "transcribed", "acted"],
    ["summarize", "acted", "summarized"],
    ["notify", "summarized", "notified"],
  ];

  it.each(happy)("%s moves %s to %s", (step, from, to) => {
    expect(advance({ state: from, step, mode: "auto", to: null })).toBe(to);
    expect(stateBefore({ step, mode: "auto", to: null })).toBe(from);
  });

  it("throws on every step run from the wrong state", () => {
    for (const [step, from] of happy) {
      for (const state of MEMO_STATES.filter((s) => s !== from)) {
        expect(() => advance({ state, step, mode: "auto", to: null })).toThrow(
          IllegalTransitionError,
        );
      }
    }
  });

  it("has no route step in any pipeline", () => {
    expect(() => advance({ state: "transcribed", step: "route", mode: "auto", to: null })).toThrow(
      IllegalTransitionError,
    );
    expect(() => stateBefore({ step: "route", mode: "auto", to: null })).toThrow(
      IllegalTransitionError,
    );
  });
});

describe("helpers", () => {
  it("nextStep names the handler step, never ingest, and stops at old and final states", () => {
    expect(nextStep({ state: "receiving", mode: "auto", to: null })).toBeNull();
    expect(nextStep({ state: "received", mode: "auto", to: null })).toBe("transcribe");
    expect(nextStep({ state: "transcribed", mode: "auto", to: null })).toBe("act");
    expect(nextStep({ state: "acted", mode: "auto", to: null })).toBe("summarize");
    expect(nextStep({ state: "summarized", mode: "auto", to: null })).toBe("notify");
    for (const state of ["routed", "needs_route", "notified", "failed"] as const) {
      expect(nextStep({ state, mode: "auto", to: null })).toBeNull();
    }
  });

  it("separates terminal from result-ready", () => {
    expect(MEMO_STATES.filter(isTerminal)).toEqual(["notified", "failed"]);
    expect(MEMO_STATES.filter(isResultReady)).toEqual(["needs_route", "notified", "failed"]);
  });

  it("stepsFrom lists the step and everything after it in the full timeline", () => {
    expect(stepsFrom("act")).toEqual(["act", "summarize", "notify"]);
    expect(stepsFrom("transcribe")).toEqual(["transcribe", "route", "act", "summarize", "notify"]);
  });
});

describe("mergeByTime", () => {
  const message = (content: string, createdAt: string): ThreadMessage => ({
    memoId: "m",
    role: "user",
    content,
    createdAt,
  });

  it("places each added message before the first later one and never reorders the base", () => {
    const base = [message("a", "10:00"), message("b", "10:05"), message("c", "10:10")];
    const extra = [
      message("x", "09:59"),
      message("y", "10:02"),
      message("z", "10:03"),
      message("w", "10:20"),
    ];

    expect(mergeByTime(base, extra).map((m) => m.content)).toEqual([
      "x",
      "a",
      "y",
      "z",
      "b",
      "c",
      "w",
    ]);
    expect(mergeByTime(base, [])).toBe(base);
  });

  it("puts a message of the same instant before the turn it led to", () => {
    const merged = mergeByTime([message("turn", "10:00")], [message("call", "10:00")]);

    expect(merged.map((m) => m.content)).toEqual(["call", "turn"]);
  });
});

describe("runsAct", () => {
  it("is every mode but transcribe without a receiver, and every mode with one", () => {
    expect(runsAct("transcribe", { chat: 1 })).toBe(true);
    expect(stepsOf("transcribe", { product: "iris" })).toContain("act");
    for (const mode of ["auto", "journal", "hermes", "tab", "chat"] as const) {
      expect(runsAct(mode, null)).toBe(true);
    }
    expect(runsAct("transcribe", null)).toBe(false);
  });
});

describe("stepsOf", () => {
  it("is ingest, transcribe, act, summarize, notify for every mode that runs act", () => {
    for (const mode of ["auto", "journal", "hermes", "tab", "chat"] as const) {
      expect(stepsOf(mode, null)).toEqual(["ingest", "transcribe", "act", "summarize", "notify"]);
    }
  });
});

describe("mode transcribe", () => {
  it("runs transcribe, then summarize and notify, with no act in between", () => {
    expect(stepsOf("transcribe", null)).toEqual(["ingest", "transcribe", "summarize", "notify"]);
    expect(nextStep({ state: "received", mode: "transcribe", to: null })).toBe("transcribe");
    expect(nextStep({ state: "transcribed", mode: "transcribe", to: null })).toBe("summarize");
    expect(nextStep({ state: "summarized", mode: "transcribe", to: null })).toBe("notify");
    expect(nextStep({ state: "notified", mode: "transcribe", to: null })).toBeNull();
    expect(advance({ state: "transcribed", step: "summarize", mode: "transcribe", to: null })).toBe(
      "summarized",
    );
    expect(advance({ state: "summarized", step: "notify", mode: "transcribe", to: null })).toBe(
      "notified",
    );
    expect(stateBefore({ step: "summarize", mode: "transcribe", to: null })).toBe("transcribed");
    expect(stateBefore({ step: "notify", mode: "transcribe", to: null })).toBe("summarized");
  });

  it("refuses the steps it does not have, and summarize from acted", () => {
    for (const step of ["route", "act"] as const) {
      expect(() => advance({ state: "transcribed", step, mode: "transcribe", to: null })).toThrow(
        IllegalTransitionError,
      );
    }
    expect(() =>
      advance({ state: "acted", step: "summarize", mode: "transcribe", to: null }),
    ).toThrow(IllegalTransitionError);
    expect(() => stateBefore({ step: "act", mode: "transcribe", to: null })).toThrow(
      IllegalTransitionError,
    );
  });
});

describe("optional steps", () => {
  it("is summarize only, and a skipped one leaves the memo in the state the step would have reached", () => {
    expect(isOptionalStep("summarize")).toBe(true);
    for (const step of ["transcribe", "act", "notify"] as const)
      expect(isOptionalStep(step)).toBe(false);
    expect(stateAfter("summarize")).toBe("summarized");
  });
});

describe("canRetryFrom", () => {
  it("allows any pipeline step up to the failed one", () => {
    expect(canRetryFrom({ from: "transcribe", failedStep: "act", mode: "auto", to: null })).toBe(
      true,
    );
    expect(canRetryFrom({ from: "act", failedStep: "act", mode: "auto", to: null })).toBe(true);
    expect(canRetryFrom({ from: "notify", failedStep: "act", mode: "auto", to: null })).toBe(false);
    expect(canRetryFrom({ from: "act", failedStep: "transcribe", mode: "auto", to: null })).toBe(
      false,
    );
  });

  it("treats an old failed(route) as failed at act", () => {
    expect(canRetryFrom({ from: "transcribe", failedStep: "route", mode: "auto", to: null })).toBe(
      true,
    );
    expect(canRetryFrom({ from: "act", failedStep: "route", mode: "auto", to: null })).toBe(true);
    expect(canRetryFrom({ from: "notify", failedStep: "route", mode: "auto", to: null })).toBe(
      false,
    );
  });

  it("allows summarize and refuses notify after a failed summarize", () => {
    expect(canRetryFrom({ from: "act", failedStep: "summarize", mode: "auto", to: null })).toBe(
      true,
    );
    expect(
      canRetryFrom({ from: "summarize", failedStep: "summarize", mode: "auto", to: null }),
    ).toBe(true);
    expect(canRetryFrom({ from: "notify", failedStep: "summarize", mode: "auto", to: null })).toBe(
      false,
    );
  });

  it("refuses a step outside the pipeline", () => {
    expect(
      canRetryFrom({ from: "act", failedStep: "transcribe", mode: "transcribe", to: null }),
    ).toBe(false);
    expect(
      canRetryFrom({ from: "notify", failedStep: "notify", mode: "transcribe", to: null }),
    ).toBe(true);
  });
});

describe("normalizeKind", () => {
  it("trims and lower-cases", () => {
    expect(normalizeKind("  Shopping ")).toBe("shopping");
  });

  it("turns blank into null", () => {
    expect(normalizeKind("")).toBeNull();
    expect(normalizeKind("   ")).toBeNull();
  });

  it("cuts to 24 code points without splitting a surrogate pair", () => {
    expect(normalizeKind("a".repeat(40))).toBe("a".repeat(24));
    const emoji = "😀".repeat(30);
    expect(normalizeKind(emoji)).toBe("😀".repeat(24));
  });
});

describe("normalizeActions", () => {
  it("dedupes in first-seen order, trims and drops blanks", () => {
    expect(normalizeActions([" search ", "write", "search", "", "  ", "write", "read"])).toEqual([
      "search",
      "write",
      "read",
    ]);
  });

  it("keeps at most 12", () => {
    const names = Array.from({ length: 20 }, (_, i) => `tool_${i}`);
    expect(normalizeActions(names)).toEqual(names.slice(0, 12));
  });
});

describe("clipCodePoints", () => {
  it("returns short text unchanged", () => {
    expect(clipCodePoints("hello", 5)).toBe("hello");
  });

  it("cuts with an ellipsis, trimming the trailing space first", () => {
    expect(clipCodePoints("hello world", 7)).toBe("hello…");
    expect(clipCodePoints("abcdefghij", 5)).toBe("abcd…");
  });

  it("counts code points, not UTF-16 units", () => {
    expect(clipCodePoints("😀".repeat(10), 10)).toBe("😀".repeat(10));
    expect(clipCodePoints("😀".repeat(11), 10)).toBe(`${"😀".repeat(9)}…`);
  });
});
