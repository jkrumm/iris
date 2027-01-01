import { describe, expect, it } from "bun:test";
import { Glob } from "bun";
import { chmodSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  findProof,
  matcher,
  parseConfig,
  type Run,
} from "../node_modules/basalt-config/src/changed/select";
import changed from "../basalt-changed.json";
import map from "./uitest-map.json";
import { matchesPaths, readApplePaths } from "./uitest-paths";
import { changedFiles, select, shard, uiTestClasses } from "./uitest-select";

const uiTestMap = map;
const root = new URL("..", import.meta.url).pathname;
const tracked = Bun.spawnSync(["git", "ls-files", "--cached", "--others", "--exclude-standard"], {
  cwd: root,
})
  .stdout.toString()
  .split("\n")
  .filter(Boolean);
const uiTestSources = readdirSync(`${root}apple/Tests/UITests`).filter((name) =>
  name.endsWith(".swift"),
);
// On purpose not the pattern of uiTestClasses: whatever derives from the base class counts, however it is named, indented or marked.
const declaredClasses = new Set(
  (
    await Promise.all(
      uiTestSources.map((name) => Bun.file(`${root}apple/Tests/UITests/${name}`).text()),
    )
  ).flatMap((text) =>
    [...text.matchAll(/\bclass\s+(\w+)\s*:[^{]*\bIrisUITestCase\b/g)].map((hit) => hit[1] ?? ""),
  ),
);
const paths = readApplePaths(`${root}.github/workflows/apple.yml`);
const pick = (files: string[] | null) => select({ files, paths }, uiTestMap);

describe("select", () => {
  it("maps a screen's file to that screen's classes", () => {
    const { classes } = pick(["apple/Iris/HistoryView.swift"]);
    expect(classes).toEqual([
      "AccessibilityUITests",
      "HistoryScopeUITests",
      "HistorySwipeUITests",
      "SmokeUITests",
      "ThreadUITests",
    ]);
  });

  it("unions the classes of several files", () => {
    const { classes } = pick(["apple/Iris/ComposerView.swift", "apple/Iris/StatsView.swift"]);
    expect(classes).toEqual([
      "AccessibilityUITests",
      "CaptureUITests",
      "StatsSettingsUITests",
      "TypedMemoUITests",
    ]);
  });

  it("falls back to the smoke class for a file the map does not know", () => {
    expect(pick(["apple/Iris/BrandNew.swift"])).toMatchObject({
      classes: ["SmokeUITests"],
    });
    expect(pick(["apple/IrisMac/MacSidebar.swift", "apple/Iris/BrandNew.swift"]).classes).toEqual([
      "SmokeUITests",
    ]);
  });

  it("falls back to the smoke class, never the skip, when the path filter leaves no file", () => {
    for (const files of [[], ["docs/x.md", "apple/AGENTS.md", "apple/IrisMac/AGENTS.md"]])
      expect(pick(files).classes).toEqual(["SmokeUITests"]);
  });

  it("runs no uitest job for a Mac-only push with a release fragment", () => {
    expect(
      pick(["apple/IrisMac/MacSidebar.swift", ".changes/unreleased/Fixed-1.yaml"]),
    ).toMatchObject({ classes: "NONE" });
  });

  it("runs no uitest job for any file on the skip list, alone or together", () => {
    const files = [
      "apple/IrisMac/MacSidebar.swift",
      "apple/Tests/MacTests/X.swift",
      "apple/Packages/IrisCore/Tests/IrisCoreTests/X.swift",
      "contracts/fixtures/x.json",
      ".swift-format",
      ".swiftlint.yml",
      "scripts/swift-lint.ts",
      "package.json",
      "scripts/mac-shot-check.ts",
    ];
    for (const file of files) expect(pick([file]).classes, file).toBe("NONE");
    expect(pick(files).classes).toBe("NONE");
    expect(pick([...files, "apple/Tests/UnitTests/X.swift"]).classes).toEqual(["SmokeUITests"]);
  });

  it("runs the smoke class in one shard for the recipes, the workflow and the job's scripts", () => {
    for (const file of [
      "apple/Makefile.mk",
      ".github/workflows/apple.yml",
      ".github/actions/apple/action.yml",
      "scripts/sim-slim",
      "scripts/sim-stop",
      "scripts/xcb-retry",
    ]) {
      const { classes } = pick([file]);
      expect(classes, file).toEqual(["SmokeUITests"]);
      expect(Array.isArray(classes) ? shard(classes, new Map()) : [], file).toHaveLength(1);
    }
  });

  it("selects everything when the files or the path filter are unknown", () => {
    for (const base of ["", "0".repeat(40), "1".repeat(40)])
      expect(pick(changedFiles(base)), base).toMatchObject({ classes: "ALL" });
    expect(select({ files: ["contracts/x.json"], paths: null }, uiTestMap)).toMatchObject({
      classes: "ALL",
    });
  });

  it("runs the whole suite when a file the suite sits on changes, whatever else changed", () => {
    expect(pick(["apple/Iris/HistoryView.swift", "apple/project.yml"]).classes).toBe("ALL");
    expect(pick(["apple/Tests/UITests/IrisUITestCase.swift"]).classes).toBe("ALL");
  });

  it("names why each file was picked", () => {
    const { reasons } = pick(["apple/Iris/ThreadView.swift"]);
    expect(reasons).toEqual([
      "apple/Iris/ThreadView.swift: the accessibility audit: every screen's views; threads, replies, diagrams",
    ]);
  });
});

describe("uitest-map.json", () => {
  const named = new Set([
    ...uiTestMap.default,
    ...uiTestMap.noWeight,
    ...uiTestMap.rules.flatMap((rule) => rule.classes),
  ]);

  it("names only classes that exist", () => {
    for (const name of named) expect(declaredClasses.has(name), name).toBe(true);
  });

  it("covers every UI test class, so none runs only nightly by accident", () => {
    for (const name of declaredClasses) expect(named.has(name), name).toBe(true);
  });

  it("has no pattern that matches nothing", () => {
    const patterns = [
      ...uiTestMap.all,
      ...uiTestMap.skip,
      ...uiTestMap.rules.flatMap((rule) => rule.paths),
    ];
    for (const pattern of patterns) {
      const glob = new Glob(pattern);
      expect(
        tracked.some((file) => glob.match(file)),
        pattern,
      ).toBe(true);
    }
  });
});

// basalt-changed.json decides which apple.yml jobs run; its patterns repeat the workflow's path filter and the map's skip list.
describe("basalt-changed.json", () => {
  const { always, parts } = parseConfig(JSON.stringify(changed));
  const reads = (name: string) => {
    const part = parts.get(name);
    if (!part || typeof part === "string") throw new Error(`no usable part ${name}`);
    return matcher(part, always);
  };
  const filtered = tracked.filter((file) => matchesPaths(paths ?? [], [file]));
  const skipped = (file: string) => uiTestMap.skip.some((pattern) => new Glob(pattern).match(file));

  it("has check-apple read exactly what starts the workflow", () => {
    expect(tracked.filter(reads("check-apple"))).toEqual(filtered);
  });

  it("has uitest read what starts the workflow, without the map's skip list", () => {
    expect(tracked.filter(reads("uitest"))).toEqual(filtered.filter((file) => !skipped(file)));
  });

  it("has snapshots read IrisUI, IrisCore and the job's own recipe", () => {
    const read = reads("snapshots");
    for (const file of [
      "apple/Packages/IrisUI/Sources/IrisUI/X.swift",
      "apple/Packages/IrisUI/Tests/IrisUITests/__Snapshots__/x.png",
      "apple/Packages/IrisCore/Sources/IrisCore/X.swift",
      "apple/Makefile.mk",
      ".github/workflows/apple.yml",
      ".github/actions/apple/action.yml",
      "scripts/xcb-retry",
    ])
      expect(read(file), file).toBe(true);
    for (const file of ["apple/Iris/HistoryView.swift", "scripts/sim-slim", "contracts/x.json"])
      expect(read(file), file).toBe(false);
  });
});

// Pushes to master share one concurrency group, so a waiting run can be dropped. The newest run must still test its commit.
describe("the base after a dropped run", () => {
  const run = (id: number, head_sha: string): Run => ({
    id,
    head_sha,
    status: "completed",
    event: "push",
    head_commit: { tree_id: head_sha },
    head_repository: { full_name: "o/r" },
  });

  it("is the last commit where the job was green, so the diff holds the dropped commit", async () => {
    const jobs: Record<number, { name: string; conclusion: string }[]> = {
      1: [{ name: "check-apple", conclusion: "success" }],
      2: [],
    };
    const proof = await findProof("check-apple", {
      repository: "o/r",
      headTree: "newest",
      runs: [run(2, "dropped"), run(1, "green")],
      jobsOf: async (id) => jobs[id] ?? [],
      isAncestor: () => true,
      ancestorWithTree: () => undefined,
    });
    expect(proof).toEqual({ sha: "green", sameTree: false });
  });
});

describe("shard", () => {
  const weights = uiTestClasses(`${root}apple/Tests/UITests`);

  it("counts the tests of every declared class", () => {
    expect([...weights.keys()].toSorted((a, b) => a.localeCompare(b))).toEqual(
      [...declaredClasses].toSorted((a, b) => a.localeCompare(b)),
    );
    expect(weights.get("MemoDetailUITests")).toBeGreaterThan(1);
  });

  it("keeps a small selection in one job", () => {
    expect(shard(["SmokeUITests"], weights)).toEqual([
      { name: "1", only: "SmokeUITests", unit: "1" },
    ]);
  });

  it("splits a large selection, every class once, IrisTests in exactly one shard", () => {
    const all = [...weights.keys()].toSorted();
    const shards = shard(all, weights);
    expect(shards.length).toBeGreaterThan(1);
    expect(shards.length).toBeLessThanOrEqual(3);
    expect(shards.flatMap((entry) => entry.only.split(" ")).toSorted()).toEqual(all);
    expect(shards.filter((entry) => entry.unit === "1")).toHaveLength(1);
  });

  it("gives a class that skips itself no share and no shard of its own", () => {
    const counts = new Map([
      ["AUITests", 40],
      ["DemoUITests", 40],
    ]);
    expect(shard(["AUITests", "DemoUITests"], counts, ["DemoUITests"])).toEqual([
      { name: "1", only: "AUITests DemoUITests", unit: "1" },
    ]);
    expect(shard(["DemoUITests"], counts, ["DemoUITests"])).toEqual([
      { name: "1", only: "DemoUITests", unit: "1" },
    ]);
  });

  it("balances the shards by test count", () => {
    const load = (only: string) =>
      only.split(" ").reduce((sum, name) => sum + (weights.get(name) ?? 1), 0);
    const loads = shard([...weights.keys()], weights).map((entry) => load(entry.only));
    expect(Math.max(...loads) - Math.min(...loads)).toBeLessThanOrEqual(
      Math.max(...weights.values()),
    );
  });
});

describe("--outputs", () => {
  const outputs = (...args: string[]) => {
    const run = Bun.spawnSync(["bun", `${root}scripts/uitest-select.ts`, ...args, "--outputs"], {
      cwd: root,
    });
    expect(run.exitCode).toBe(0);
    return Object.fromEntries(
      run.stdout
        .toString()
        .trim()
        .split("\n")
        .map((line) => [line.slice(0, line.indexOf("=")), line.slice(line.indexOf("=") + 1)]),
    ) as Record<string, string>;
  };

  it("hands the workflow every class when the base cannot be diffed", () => {
    const everything = outputs("--base", "1".repeat(40));
    expect(everything).toMatchObject({ uitest: "true" });
    const { include } = JSON.parse(everything["matrix"] ?? "") as {
      include: { only: string }[];
    };
    expect(new Set(include.flatMap((entry) => entry.only.split(" ")))).toEqual(declaredClasses);
    expect(outputs("--all")).toEqual(everything);
  });
});

// The shell of the uitest-select step in apple.yml, run with `bunx` and `bun` stubbed: which events select and which run everything.
describe("the selection step of apple.yml", () => {
  const workflow = Bun.YAML.parse(readFileSync(`${root}.github/workflows/apple.yml`, "utf8")) as {
    jobs: { "uitest-select": { steps: { id?: string; run?: string }[] } };
  };
  const script = workflow.jobs["uitest-select"].steps.find((step) => step.id === "select")?.run;

  type Env = { EVENT: string; REF: string; FULL: string; PICTURES?: string };

  /** The `bun` and `bunx` calls the step makes for one event, and the job outputs it writes. */
  const select = (env: Env, answer = "check-apple=true"): { calls: string[]; output: string } => {
    const dir = mkdtempSync(join(tmpdir(), "apple-select-"));
    try {
      for (const name of ["bun", "bunx"]) {
        writeFileSync(
          join(dir, name),
          `#!/bin/sh\necho "${name} $*" >>"${dir}/calls"\necho ${answer}\n`,
        );
        chmodSync(join(dir, name), 0o755);
      }
      const run = Bun.spawnSync(["bash", "-e", "-c", script ?? "exit 1"], {
        env: {
          ...env,
          PATH: `${dir}:/usr/bin:/bin`,
          GITHUB_OUTPUT: join(dir, "output"),
          GITHUB_STEP_SUMMARY: join(dir, "summary"),
        },
        stderr: "pipe",
      });
      expect(run.exitCode, run.stderr.toString()).toBe(0);
      return {
        calls: readFileSync(join(dir, "calls"), "utf8").trim().split("\n"),
        output: readFileSync(join(dir, "output"), "utf8"),
      };
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  };
  const calls = (env: Env): string[] => select(env).calls;

  const branch = "refs/heads/feature";
  const master = "refs/heads/master";
  const push = () => calls({ EVENT: "push", REF: master, FULL: "" });

  it("selects on a push by what changed", () => {
    expect(push().join("\n")).toContain("basalt-changed select");
    expect(push().join("\n")).not.toContain("--all");
  });

  it("selects on a hand start on a branch exactly as on a push", () => {
    expect(calls({ EVENT: "workflow_dispatch", REF: branch, FULL: "false" })).toEqual(push());
  });

  it("runs check-apple when the pictures are asked for, though it saw no change", () => {
    const env = { EVENT: "workflow_dispatch", REF: branch, FULL: "false" };
    const unchanged = "check-apple=false";
    expect(select(env, unchanged).output).toContain(unchanged);
    expect(select({ ...env, PICTURES: "true" }, unchanged).output).toContain("check-apple=true");
  });

  it.each([
    ["a hand start on master", { EVENT: "workflow_dispatch", REF: master, FULL: "false" }],
    ["a full hand start on a branch", { EVENT: "workflow_dispatch", REF: branch, FULL: "true" }],
    ["the nightly", { EVENT: "schedule", REF: master, FULL: "" }],
  ])("runs everything on %s", (_name, env) => {
    expect(calls(env)).toEqual(["bun scripts/uitest-select.ts --all --outputs"]);
  });
});
