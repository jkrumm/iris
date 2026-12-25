// Which simulator jobs does a change need? `apple.yml` runs this on a push or pull request, over the changed files its own path filter
// matches: the XCUITest classes whose screens they belong to (scripts/uitest-map.json), the smoke class when nothing maps, `ALL` when a
// file the whole suite sits on changed, `NONE` when every one is on the map's `skip` list (the iOS app and its tests compile none of
// them); and whether the IrisUI snapshots can have changed (the map's `snapshots` list). The full suite and the snapshots run nightly
// and on workflow_dispatch. stdout is the answer (`ALL`, `NONE` or space-separated class names), stderr the reasons.
//
//   bun scripts/uitest-select.ts (--base <sha|ref> | --all) [--map scripts/uitest-map.json] [--outputs]
//
// `--outputs` prints the answer as GitHub Actions step outputs instead: `uitest=` and `snapshots=` (true or false: the jobs' `if`) and
// `matrix=`, the classes (`ALL` is every class in apple/Tests/UITests) split into balanced shards, one hosted job each, with `IrisTests`
// in the lightest one. A hosted runner is 3 cores and 7 GB and stalls now and then, so a job that runs 36 tests in a row (about 60
// minutes) has no room left for one stall.
//
// A base that cannot be diffed (a rewritten history, a missing object) selects everything: an unknown change never runs less than a
// known one.
import { Glob } from "bun";
import { readdirSync, readFileSync } from "node:fs";
import { matchesPaths, readApplePaths } from "./merge-guard";

export interface UiTestRule {
  name: string;
  paths: string[];
  classes: string[];
}

export interface UiTestMap {
  default: string[];
  all: string[];
  /** Files the `uitest` job cannot see: a change of only these runs no shard. */
  skip: string[];
  /** Files the `snapshots` job can see. */
  snapshots: string[];
  /** Classes that skip themselves in `apple.yml`: they take no share of a shard. */
  noWeight: string[];
  rules: UiTestRule[];
}

export interface Selection {
  /** `ALL`, the classes to run (sorted), or `NONE`: no `uitest` job. */
  classes: "ALL" | "NONE" | string[];
  snapshots: boolean;
  reasons: string[];
}

export interface Change {
  /** The changed files; null when they are unknown. */
  files: string[] | null;
  /** The workflow's path filter; null when it cannot be read. */
  paths: string[] | null;
}

const matches = (patterns: string[], file: string): boolean =>
  patterns.some((pattern) => new Glob(pattern).match(file));

export function select({ files, paths }: Change, map: UiTestMap): Selection {
  if (files === null || paths === null) {
    const unknown = files === null ? "the changed files are" : "the path filter of apple.yml is";
    return { classes: "ALL", snapshots: true, reasons: [`${unknown} unknown -> everything`] };
  }
  const seen = files.filter((file) => matchesPaths(paths, [file]));
  return {
    ...selectClasses(seen, map),
    snapshots: seen.some((file) => matches(map.snapshots, file)),
  };
}

function selectClasses(files: string[], map: UiTestMap): Omit<Selection, "snapshots"> {
  const shared = files.find((file) => matches(map.all, file));
  if (shared) return { classes: "ALL", reasons: [`${shared}: the whole suite sits on it -> ALL`] };

  if (files.length > 0 && files.every((file) => matches(map.skip, file)))
    return {
      classes: "NONE",
      reasons: [`the iOS app and its tests see none of the ${files.length} files -> no uitest job`],
    };

  const reasons: string[] = [];
  const picked = new Set<string>();
  for (const file of files) {
    const rules = map.rules.filter((rule) => matches(rule.paths, file));
    for (const rule of rules) for (const name of rule.classes) picked.add(name);
    if (rules.length > 0) reasons.push(`${file}: ${rules.map((rule) => rule.name).join("; ")}`);
  }
  if (picked.size > 0) return { classes: [...picked].toSorted(), reasons };

  reasons.push(
    files.length === 0
      ? "no changed file matches the path filter -> default"
      : `no changed file maps to a UI test (${files.length} files) -> default`,
  );
  return { classes: [...map.default].toSorted(), reasons };
}

export interface Shard {
  name: string;
  /** Space-separated class names, `make uitest ONLY=`. */
  only: string;
  /** "1" when the shard also runs `IrisTests` (`make uitest UNIT=`), else empty. */
  unit: "1" | "";
}

/** Tests one hosted job takes on: about 15 minutes of UI tests next to the build and the unit phase. */
const TESTS_PER_SHARD = 18;
const MAX_SHARDS = 3;

/** `class -> test count` of every UI test class in the directory (the weight of a class when a suite is split). */
export function uiTestClasses(dir: string): Map<string, number> {
  const classes = new Map<string, number>();
  for (const name of readdirSync(dir).filter((entry) => entry.endsWith(".swift"))) {
    let current: string | null = null;
    for (const line of readFileSync(`${dir}/${name}`, "utf8").split("\n")) {
      const declared = line.match(/^(?:final )?class (\w+UITests)\b/);
      if (declared?.[1]) {
        current = declared[1];
        classes.set(current, 0);
      } else if (current && /^\s+func test\w*\(/.test(line)) {
        classes.set(current, (classes.get(current) ?? 0) + 1);
      }
    }
  }
  return classes;
}

/**
 * Splits `classes` into at most `MAX_SHARDS` shards of about `TESTS_PER_SHARD` tests, heaviest class first onto the lightest shard.
 * A `noWeight` class rides along: it never opens a shard of its own next to others.
 */
export function shard(
  classes: string[],
  weights: Map<string, number>,
  noWeight: string[] = [],
): Shard[] {
  const weight = (name: string) =>
    noWeight.includes(name) ? 0 : Math.max(weights.get(name) ?? 1, 1);
  const total = classes.reduce((sum, name) => sum + weight(name), 0);
  const count = Math.min(
    Math.max(Math.ceil(total / TESTS_PER_SHARD), 1),
    MAX_SHARDS,
    classes.filter((name) => weight(name) > 0).length,
  );
  const shards = Array.from({ length: Math.max(count, 1) }, () => ({
    names: [] as string[],
    load: 0,
  }));
  const lightest = () => shards.reduce((best, next) => (next.load < best.load ? next : best));
  for (const name of classes.toSorted((a, b) => weight(b) - weight(a) || a.localeCompare(b))) {
    const target = lightest();
    target.names.push(name);
    target.load += weight(name);
  }
  const unitShard = lightest();
  return shards.map((entry, index) => ({
    name: String(index + 1),
    only: entry.names.toSorted().join(" "),
    unit: entry === unitShard ? "1" : "",
  }));
}

function git(args: string[]): string | null {
  const run = Bun.spawnSync(["git", ...args], { stdout: "pipe", stderr: "pipe" });
  return run.exitCode === 0 ? run.stdout.toString() : null;
}

/** Files changed since `base`: the merge-base diff, or the plain one when the two share no history; null when neither works. */
export function changedFiles(base: string): string[] | null {
  if (base === "" || /^0+$/.test(base)) return null;
  for (const range of [[`${base}...HEAD`], [base, "HEAD"]]) {
    const out = git(["diff", "--name-only", "--no-renames", ...range]);
    if (out !== null) return out.split("\n").filter(Boolean);
  }
  return null;
}

if (import.meta.main) {
  const args = process.argv.slice(2);
  const value = (flag: string) => {
    const at = args.indexOf(flag);
    return at === -1 ? undefined : args[at + 1];
  };
  const mapPath = value("--map") ?? new URL("./uitest-map.json", import.meta.url).pathname;
  const map = (await Bun.file(mapPath).json()) as UiTestMap;
  const root = new URL("..", import.meta.url).pathname;
  const { classes, snapshots, reasons } = args.includes("--all")
    ? { classes: "ALL" as const, snapshots: true, reasons: ["asked for everything"] }
    : select(
        {
          files: changedFiles(value("--base") ?? ""),
          paths: readApplePaths(`${root}.github/workflows/apple.yml`),
        },
        map,
      );
  const answer = Array.isArray(classes) ? classes.join(" ") : classes;
  for (const reason of reasons) console.error(`uitest subset: ${reason}`);
  console.error(`uitest subset: ${answer}, snapshots: ${snapshots}`);

  if (args.includes("--outputs")) {
    const weights = uiTestClasses(`${root}apple/Tests/UITests`);
    const names = classes === "ALL" ? [...weights.keys()].toSorted() : classes;
    const include = names === "NONE" ? [] : shard(names, weights, map.noWeight);
    console.log(`uitest=${include.length > 0}`);
    console.log(`snapshots=${snapshots}`);
    console.log(`matrix=${JSON.stringify({ include })}`);
  } else {
    console.log(answer);
  }
}
