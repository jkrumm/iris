import { describe, expect, it } from "bun:test";
import { Glob } from "bun";
import {
  chmodSync,
  existsSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { matcher, parseConfig } from "../node_modules/basalt-config/src/changed/select";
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

  /** What `gh` answers: the runs of apple.yml on master and the jobs of each; absent, every call fails. */
  type GitHub = { runs: { id: number; event: string; hoursAgo: number }[]; checkApple: string };

  /** The `bun` and `bunx` calls the step makes for one event, and the job outputs it writes. */
  const select = (
    env: Env,
    answer = "check-apple=true",
    github?: GitHub,
  ): { calls: string[]; output: string } => {
    const dir = mkdtempSync(join(tmpdir(), "apple-select-"));
    try {
      for (const name of ["bun", "bunx"]) {
        writeFileSync(
          join(dir, name),
          `#!/bin/sh\necho "${name} $*" >>"${dir}/calls"\necho ${answer}\n`,
        );
        chmodSync(join(dir, name), 0o755);
      }
      if (github) {
        writeFileSync(
          join(dir, "runs.json"),
          JSON.stringify({
            workflow_runs: github.runs.map(({ id, event, hoursAgo }) => ({
              id,
              event,
              updated_at: `${new Date(Date.now() - hoursAgo * 3_600_000).toISOString().slice(0, 19)}Z`,
            })),
          }),
        );
        writeFileSync(
          join(dir, "jobs.json"),
          JSON.stringify({ jobs: [{ name: "check-apple", conclusion: github.checkApple }] }),
        );
      }
      writeFileSync(
        join(dir, "gh"),
        github
          ? `#!/bin/sh\ncase "$2" in */jobs*) cat "${dir}/jobs.json" ;; *) cat "${dir}/runs.json" ;; esac\n`
          : "#!/bin/sh\nexit 1\n",
      );
      chmodSync(join(dir, "gh"), 0o755);
      const run = Bun.spawnSync(["bash", "-e", "-c", script ?? "exit 1"], {
        env: {
          ...env,
          GITHUB_REPOSITORY: "example/iris",
          PATH: `${dir}:/usr/bin:/bin`,
          GITHUB_OUTPUT: join(dir, "output"),
          GITHUB_STEP_SUMMARY: join(dir, "summary"),
        },
        stderr: "pipe",
      });
      expect(run.exitCode, run.stderr.toString()).toBe(0);
      return {
        // no file when the step needed neither `bun` nor `bunx`
        calls: existsSync(join(dir, "calls"))
          ? readFileSync(join(dir, "calls"), "utf8").trim().split("\n")
          : [],
        output: readFileSync(join(dir, "output"), "utf8"),
      };
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  };
  const calls = (env: Env): string[] => select(env).calls;

  const branch = "refs/heads/feature";
  const master = "refs/heads/master";
  const pr = () => calls({ EVENT: "pull_request", REF: branch, FULL: "" });

  it("selects on a pull request by what changed", () => {
    expect(pr().join("\n")).toContain("basalt-changed select");
    expect(pr().join("\n")).not.toContain("--all");
  });

  it("selects on a hand start on a branch exactly as on a pull request", () => {
    expect(calls({ EVENT: "workflow_dispatch", REF: branch, FULL: "false" })).toEqual(pr());
  });

  const noMac = [
    "uitest=false",
    'matrix={"include":[]}',
    "check-apple=false",
    "snapshots=false",
    "",
  ].join("\n");

  it("runs check-apple alone on a branch when the pictures are asked for", () => {
    const env = { EVENT: "workflow_dispatch", REF: branch, FULL: "false", PICTURES: "true" };
    expect(select(env)).toEqual({
      calls: [],
      output: noMac.replace("check-apple=false", "check-apple=true"),
    });
    for (const everything of [
      { ...env, FULL: "true" },
      { ...env, REF: master },
    ])
      expect(calls(everything)).toEqual(["bun scripts/uitest-select.ts --all --outputs"]);
  });

  const nightly = { EVENT: "schedule", REF: master, FULL: "" };
  const ran = (hoursAgo: number, event = "workflow_dispatch", checkApple = "success") => ({
    runs: [{ id: 7, event, hoursAgo }],
    checkApple,
  });

  it("chooses no Mac job for the nightly after a green full run in the last 24 hours", () => {
    for (const event of ["workflow_dispatch", "schedule"])
      expect(select(nightly, "check-apple=true", ran(23, event)), event).toEqual({
        calls: [],
        output: noMac,
      });
  });

  it.each([
    ["the last full run is older", ran(25)],
    ["the only run is a nightly that chose nothing", ran(2, "schedule", "skipped")],
    ["the only run is a pull request's", ran(2, "pull_request")],
    ["there is no green run", { runs: [], checkApple: "success" }],
    ["GitHub cannot be read", undefined],
  ])("runs everything on the nightly when %s", (_name, github) => {
    expect(select(nightly, "check-apple=true", github).calls).toEqual([
      "bun scripts/uitest-select.ts --all --outputs",
    ]);
  });

  it.each([
    [
      "a hand start on master, a batch run included",
      { EVENT: "workflow_dispatch", REF: master, FULL: "false" },
    ],
    ["a full hand start on a branch", { EVENT: "workflow_dispatch", REF: branch, FULL: "true" }],
  ])("runs everything on %s", (_name, env) => {
    expect(calls(env)).toEqual(["bun scripts/uitest-select.ts --all --outputs"]);
  });
});

// The factory's batch (project.yaml `batch`) runs apple.yml once for many landed changes, by dispatch with the commit to test.
describe("apple.yml as the batch workflow", () => {
  const text = readFileSync(`${root}.github/workflows/apple.yml`, "utf8");
  const workflow = Bun.YAML.parse(text) as {
    "run-name": string;
    on: Record<string, { inputs?: Record<string, unknown> }>;
    jobs: Record<string, { steps: { uses?: string; with?: { ref?: string } }[] }>;
  };
  const project = Bun.YAML.parse(readFileSync(`${root}project.yaml`, "utf8")) as {
    batch: { workflow: string; paths: string[] };
  };

  it("starts on no push and takes the commit as `sha`", () => {
    expect(workflow.on["push"]).toBeUndefined();
    expect(Object.keys(workflow.on["workflow_dispatch"]?.inputs ?? {})).toContain("sha");
  });

  it("names the tested commit in the run name, which the factory and the release hooks read", () => {
    expect(workflow["run-name"]).toContain("format('CI full run of {0}', inputs.sha)");
  });

  it("checks out that commit in every job", () => {
    for (const [name, job] of Object.entries(workflow.jobs)) {
      const checkout = job.steps.find((step) => step.uses?.startsWith("actions/checkout@"));
      expect(checkout?.with?.ref, name).toBe("${{ inputs.sha }}");
    }
  });

  it("counts a landed change as the batch's by the workflow's own paths", () => {
    const own = (paths ?? []).filter((path) => !path.startsWith("!"));
    expect(project.batch).toMatchObject({ workflow: "apple.yml", paths: own });
  });
});
