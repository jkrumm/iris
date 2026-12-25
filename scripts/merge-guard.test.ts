import { describe, expect, it } from "bun:test";
import {
  type CiRun,
  type GuardPorts,
  demoStreak,
  evaluate,
  headState,
  judge,
  masterRed,
  matchesPaths,
} from "./merge-guard";

const APPLE_PATHS = [
  "apple/**",
  "!apple/*.md",
  "!apple/**/*.md",
  "contracts/**",
  "apple/Makefile.mk",
  "scripts/uitest-*",
];

const run = (status: string, conclusion: string): CiRun => ({
  status,
  conclusion,
  url: "https://example.com/run/1",
});
const green = run("completed", "success");

const ports = (options: {
  known?: boolean;
  rebased?: boolean;
  runs?: CiRun[] | null;
  /** master's demo-apps.yml runs (default none) */
  demo?: CiRun[] | null;
  /** the head's check.yml runs (default green) */
  headCheck?: CiRun[] | null;
  /** the head's apple.yml runs (default none) */
  headApple?: CiRun[] | null;
  files?: string[] | null;
  paths?: string[] | null;
}): GuardPorts => ({
  git(args) {
    if (args[0] === "rev-parse") return options.known === false ? null : "abc123";
    if (args[0] === "merge-base") return options.rebased === false ? null : "";
    return "";
  },
  ciRuns: () => (options.runs === undefined ? [green] : options.runs),
  demoRuns: () => (options.demo === undefined ? [] : options.demo),
  headRuns: (workflow) =>
    workflow === "check.yml"
      ? options.headCheck === undefined
        ? [green]
        : options.headCheck
      : options.headApple === undefined
        ? []
        : options.headApple,
  changedFiles: () => (options.files === undefined ? ["server/src/app.ts"] : options.files),
  applePaths: () => (options.paths === undefined ? APPLE_PATHS : options.paths),
});

describe("masterRed", () => {
  it("refuses when the runs cannot be read", () => {
    expect(masterRed(null)).toContain("cannot be read");
  });

  it("refuses when every run is cancelled", () => {
    expect(masterRed([run("completed", "cancelled")])).toContain("no finished CI run");
  });

  it("refuses while the last run is still running", () => {
    expect(masterRed([run("in_progress", "")])).toContain("still running");
  });

  it("refuses a failed last run", () => {
    expect(masterRed([run("completed", "failure")])).toContain("failure");
  });

  it("is clear for a success behind a cancelled newer run", () => {
    expect(masterRed([run("completed", "cancelled"), green])).toBeNull();
  });
});

describe("demoStreak", () => {
  const red = run("completed", "failure");

  it("is clear for no runs, one red run or an unreadable list", () => {
    expect(demoStreak([])).toBeNull();
    expect(demoStreak([red])).toBeNull();
    expect(demoStreak(null)).toBeNull();
  });

  it("is clear when either of the last two finished runs is green", () => {
    expect(demoStreak([red, green])).toBeNull();
    expect(demoStreak([green, red])).toBeNull();
  });

  it("names two red runs in a row, skipping a replaced run and one that is still going", () => {
    const streak = demoStreak([run("in_progress", ""), run("completed", "cancelled"), red, red]);
    expect(streak).toContain("failed twice in a row");
  });

  it("reaches back over a cancelled run to the green one before it", () => {
    expect(demoStreak([red, run("completed", "cancelled"), green])).toBeNull();
  });
});

describe("evaluate", () => {
  it("warns, without refusing, when master's demo failed twice", () => {
    const demo = [run("completed", "failure"), run("completed", "failure")];
    const verdict = evaluate(ports({ demo }));
    expect(verdict.refusals).toEqual([]);
    expect(verdict.warnings).toHaveLength(1);
    expect(evaluate(ports({ demo: [run("completed", "failure"), green] })).warnings).toEqual([]);
  });

  it("refuses when origin/master is unknown", () => {
    expect(evaluate(ports({ known: false })).refusals).toEqual([
      "origin/master is unknown: git fetch origin master",
    ]);
  });

  it("refuses a branch that does not contain origin/master", () => {
    const { refusals } = evaluate(ports({ rebased: false }));
    expect(refusals).toHaveLength(1);
    expect(refusals[0]).toContain("git rebase origin/master");
  });

  it("skips the CI check with allowRed", () => {
    expect(
      evaluate(ports({ runs: [run("completed", "failure")] }), { allowRed: true }).refusals,
    ).toEqual([]);
  });

  it("still refuses a red master without allowRed", () => {
    expect(evaluate(ports({ runs: [run("completed", "failure")] })).refusals).toHaveLength(1);
  });

  it("is clear when rebased on a green master", () => {
    expect(evaluate(ports({})).refusals).toEqual([]);
  });
});

describe("matchesPaths", () => {
  it("matches the workflow's globs", () => {
    expect(matchesPaths(APPLE_PATHS, ["apple/Packages/IrisCore/Foo.swift"])).toBe(true);
    expect(matchesPaths(APPLE_PATHS, ["scripts/uitest-map.json"])).toBe(true);
    expect(matchesPaths(APPLE_PATHS, ["server/src/app.ts", "docs/TDD.md"])).toBe(false);
  });

  it("lets a `!` glob exclude markdown under apple/, and a mixed change still matches", () => {
    expect(matchesPaths(APPLE_PATHS, ["apple/AGENTS.md"])).toBe(false);
    expect(matchesPaths(APPLE_PATHS, ["apple/Packages/IrisUI/AGENTS.md"])).toBe(false);
    expect(matchesPaths(APPLE_PATHS, ["apple/AGENTS.md", "apple/Iris/RootView.swift"])).toBe(true);
    expect(matchesPaths(APPLE_PATHS, ["Makefile", "web/src/app.ts"])).toBe(false);
    expect(matchesPaths(APPLE_PATHS, ["apple/Makefile.mk"])).toBe(true);
  });
});

describe("headState", () => {
  it("is pending while the run goes and none before one exists", () => {
    expect(headState("check.yml", [run("in_progress", "")]).kind).toBe("pending");
    expect(headState("check.yml", []).kind).toBe("none");
  });

  it("is red on a failure and pending on an unreadable list (a gh hiccup is retried by --wait)", () => {
    expect(headState("check.yml", [run("completed", "failure")]).kind).toBe("red");
    expect(headState("check.yml", null).kind).toBe("pending");
  });

  it("treats an unreadable master list or a master run still going as pending, not final", () => {
    for (const runs of [null, [run("in_progress", "")]]) {
      const verdict = evaluate(ports({ runs }));
      expect(verdict.refusals).toEqual([]);
      expect(verdict.pending).toHaveLength(1);
    }
  });

  it("skips a cancelled newer run", () => {
    expect(headState("check.yml", [run("completed", "cancelled"), green]).kind).toBe("green");
  });
});

describe("evaluate: the head's CI", () => {
  it("is pending (not final) while check.yml runs on the head", () => {
    const verdict = evaluate(ports({ headCheck: [run("in_progress", "")] }));
    expect(verdict.refusals).toEqual([]);
    expect(verdict.pending).toHaveLength(1);
  });

  it("refuses a red head even with allowRed", () => {
    const verdict = evaluate(ports({ headCheck: [run("completed", "failure")] }), {
      allowRed: true,
    });
    expect(verdict.refusals).toHaveLength(1);
  });

  it("waits for a head with no run yet", () => {
    expect(evaluate(ports({ headCheck: [] })).pending).toHaveLength(1);
  });

  it("does not need apple.yml when no changed file matches its filter", () => {
    expect(evaluate(ports({ files: ["server/src/app.ts"], headApple: [] }))).toEqual({
      warnings: [],
      refusals: [],
      pending: [],
    });
  });

  it("needs a green apple.yml run when apple/** changed", () => {
    const files = ["apple/Packages/IrisCore/Foo.swift"];
    expect(evaluate(ports({ files, headApple: [] })).pending).toHaveLength(1);
    expect(
      evaluate(ports({ files, headApple: [run("completed", "failure")] })).refusals,
    ).toHaveLength(1);
    expect(evaluate(ports({ files, headApple: [green] }))).toEqual({
      warnings: [],
      refusals: [],
      pending: [],
    });
  });

  it("refuses when it cannot tell whether apple.yml applies", () => {
    expect(evaluate(ports({ files: null })).refusals).toHaveLength(1);
    expect(evaluate(ports({ paths: null })).refusals).toHaveLength(1);
  });
});

describe("judge: one round of --wait", () => {
  it("fetches every round, so a master that moved during the wait is refused", () => {
    let fetched = 0;
    const base = ports({});
    const moving: GuardPorts = {
      ...base,
      git(args) {
        if (args[0] === "fetch") fetched += 1;
        if (args[0] === "merge-base" && fetched > 1) return null;
        return base.git(args);
      },
    };
    expect(judge(moving).refusals).toEqual([]);
    expect(judge(moving).refusals[0]).toContain("master moved");
  });

  it("is pending, never clear, when the fetch fails", () => {
    const base = ports({});
    const offline: GuardPorts = {
      ...base,
      git: (args) => (args[0] === "fetch" ? null : base.git(args)),
    };
    expect(judge(offline).pending[0]).toContain("fetch");
    expect(judge(offline, { noFetch: true }).pending).toEqual([]);
  });
});
