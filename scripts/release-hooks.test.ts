import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import { chmod, mkdir, mkdtemp, readFile, rm, utimes, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

const SCRIPT = join(import.meta.dir, "release-hooks.sh");
const ready = Boolean(Bun.which("zsh") && Bun.which("git") && Bun.which("jq"));
const HOUR = 3600;
const SPAWN_LIMIT_MS = 20_000;

let dir: string;
let home: string;
let app: string;

// A per-test timeout cannot stop Bun.spawnSync: without its own limit, one hung child held the whole step
// until the slot's 30 min run limit and named nothing. The error names the command; Bun names the test.
function run(cmd: string[], options: Omit<Parameters<typeof Bun.spawnSync>[1] & {}, "timeout">) {
  const r = Bun.spawnSync(cmd, {
    ...options,
    timeout: SPAWN_LIMIT_MS,
    killSignal: "SIGKILL",
  });
  if (r.exitedDueToTimeout) {
    const output = `${r.stdout ?? ""}${r.stderr ?? ""}`;
    throw new Error(`hung for ${SPAWN_LIMIT_MS / 1000} s: ${cmd.join(" ")}\n${output}`);
  }
  return r;
}

function git(...args: string[]) {
  const r = run(["git", "-C", app, ...args], {
    env: {
      ...process.env,
      GIT_AUTHOR_NAME: "t",
      GIT_AUTHOR_EMAIL: "t@example.com",
      GIT_COMMITTER_NAME: "t",
      GIT_COMMITTER_EMAIL: "t@example.com",
    },
  });
  if (r.exitCode !== 0) throw new Error(String(r.stderr));
  return String(r.stdout).trim();
}

async function commit(file: string, body: string) {
  await mkdir(join(app, file, ".."), { recursive: true });
  await writeFile(join(app, file), body);
  git("add", "-A");
  git("commit", "-q", "-m", `change ${file} ${body}`);
  return git("rev-parse", "HEAD");
}

// An apple/ change that carries a release note, as the fragment gate requires of a change a user can notice.
async function commitWithNote(file: string, body: string, fragment: string) {
  await mkdir(join(app, ".changes", "unreleased"), { recursive: true });
  await writeFile(join(app, ".changes", "unreleased", fragment), "kind: Changed\nbody: x\n");
  return commit(file, body);
}

async function setMarker(hook: "testflight" | "mac-release", sha: string, ageSecs: number) {
  const file = join(home, `${hook}-sha`);
  await writeFile(file, `${sha}\n`);
  const t = new Date(Date.now() - ageSecs * 1000);
  await utimes(file, t, t);
}

function decide(sha: string, env: Record<string, string> = {}) {
  const r = run(["zsh", SCRIPT, sha], {
    env: {
      ...process.env,
      DRY_RUN: "1",
      RELEASE_HOME: home,
      APP_DIR: app,
      FACTORY_BIN: join(dir, "factory-stub"),
      APPLE_RUNS_BIN: join(dir, "runs-stub"),
      APPLE_JOBS_BIN: join(dir, "jobs-stub"),
      ...env,
    },
  });
  return String(r.stdout) + String(r.stderr);
}

type Run = [
  sha: string,
  event: "push" | "schedule" | "workflow_dispatch",
  conclusion: string,
  title?: string,
];

// A stand-in for the apple.yml runs request. Runs are given oldest first.
async function writeRuns(...runs: Run[]) {
  const workflow_runs = runs.map(([head_sha, event, conclusion, display_title], i) => ({
    id: i + 1,
    display_title,
    head_sha,
    event,
    conclusion,
    created_at: new Date(Date.UTC(2026, 0, 1, 0, i)).toISOString(),
  }));
  await writeFile(join(dir, "runs.json"), JSON.stringify({ workflow_runs }));
  await writeRunsStub(`cat "${join(dir, "runs.json")}"`);
}

async function writeRunsStub(body: string) {
  const file = join(dir, "runs-stub");
  await writeFile(file, `#!/bin/sh\n${body}\n`);
  await chmod(file, 0o755);
}

// A stand-in for the jobs request of one run: every run has `count` jobs and a passed check-apple.
async function writeJobsStub(body: string) {
  const file = join(dir, "jobs-stub");
  await writeFile(file, `#!/bin/sh\n${body}\n`);
  await chmod(file, 0o755);
}
const jobCount = (count: number) =>
  writeJobsStub(
    `printf '{"total_count":${count},"jobs":[{"name":"check-apple","conclusion":"success"}]}'`,
  );
// A nightly that chose no Mac job: green, every Apple job skipped.
const noMacJobs = () =>
  writeJobsStub(
    `printf '{"total_count":3,"jobs":[{"name":"uitest-select","conclusion":"success"},{"name":"check-apple","conclusion":"skipped"}]}'`,
  );

// The default: a green full run on the newest commit.
const allGreen = () =>
  writeRunsStub(
    `printf '{"workflow_runs":[{"head_sha":"%s","event":"schedule","conclusion":"success","created_at":"x"}]}' "$(git -C "${app}" rev-parse HEAD)"`,
  );

// A stand-in for `factory slot run`: exits with <rc> (75 = no slot free) without running the command.
async function writeStub(rc: number) {
  const file = join(dir, "factory-stub");
  await writeFile(file, `#!/bin/sh\nexit ${rc}\n`);
  await chmod(file, 0o755);
}

const starts = (out: string, hook: string) =>
  out.split("\n").filter((l) => l.includes(`${hook} DRY_RUN would start`)).length;

describe.skipIf(!ready)("release-hooks gate", () => {
  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "release-hooks-test-"));
    home = join(dir, "home");
    app = join(dir, "app");
    await mkdir(home, { recursive: true });
    await mkdir(app, { recursive: true });
    await writeFile(join(home, "release.env"), "TESTFLIGHT=1\nMAC_RELEASE=1\n");
    git("init", "-q");
    await writeFile(join(app, "Makefile"), "mac-release:\n\t@true\n");
    await writeStub(0);
    await jobCount(3);
    await allGreen();
  });
  afterEach(() => rm(dir, { recursive: true, force: true }));

  it("several apple/ commits in a day start one release per hook", async () => {
    const base = await commit("apple/a.swift", "1");
    await setMarker("testflight", base, 25 * HOUR);
    await setMarker("mac-release", base, 25 * HOUR);
    await commit("apple/a.swift", "2");
    await commit("apple/b.swift", "3");
    const head = await commitWithNote("apple/a.swift", "4", "Changed-1.yaml");
    const out = decide(head);
    expect(starts(out, "testflight")).toBe(1);
    expect(starts(out, "mac")).toBe(1);
  });

  it("waits until the last release is 24 hours old", async () => {
    const base = await commit("apple/a.swift", "1");
    await setMarker("testflight", base, 23 * HOUR);
    await setMarker("mac-release", base, 23 * HOUR);
    const head = await commitWithNote("apple/a.swift", "2", "Changed-1.yaml");
    const out = decide(head);
    expect(starts(out, "testflight")).toBe(0);
    expect(starts(out, "mac")).toBe(0);
    expect(out).toContain("minimum 24 h between automatic releases");
  });

  it("does not run without an apple/ change", async () => {
    const base = await commit("apple/a.swift", "1");
    await setMarker("testflight", base, 25 * HOUR);
    await setMarker("mac-release", base, 25 * HOUR);
    const head = await commit("server/x.ts", "2");
    const out = decide(head);
    expect(starts(out, "testflight")).toBe(0);
    expect(starts(out, "mac")).toBe(0);
  });

  it("keeps the weekly TestFlight rebuild, not a Mac one", async () => {
    const head = await commit("apple/a.swift", "1");
    await setMarker("testflight", head, 8 * 24 * HOUR);
    await setMarker("mac-release", head, 8 * 24 * HOUR);
    const out = decide(head);
    expect(starts(out, "testflight")).toBe(1);
    expect(out).toContain("weekly rebuild");
    expect(starts(out, "mac")).toBe(0);
  });

  it("an apple/ change with no new note and a marker under 7 days is not due, and says why", async () => {
    const base = await commit("apple/a.swift", "1");
    await setMarker("testflight", base, 25 * HOUR);
    await setMarker("mac-release", base, 25 * HOUR);
    const head = await commit("apple/Packages/IrisUI/BasaltTokens.generated.swift", "3.32.0");
    const out = decide(head);
    expect(starts(out, "testflight")).toBe(0);
    expect(starts(out, "mac")).toBe(0);
    expect(out).toContain("testflight not due at");
    expect(out).toContain("no release note is new");
  });

  it("an apple/ change with no new note and a marker over 7 days is due, on both hooks", async () => {
    const base = await commit("apple/a.swift", "1");
    await setMarker("testflight", base, 8 * 24 * HOUR);
    await setMarker("mac-release", base, 8 * 24 * HOUR);
    const head = await commit("apple/a.swift", "2");
    const out = decide(head);
    expect(starts(out, "testflight")).toBe(1);
    expect(starts(out, "mac")).toBe(1);
    expect(out).toContain("without a release note");
    expect(out).toContain("weekly fallback");
  });

  it("an apple/ change with a new note is due", async () => {
    const base = await commit("apple/a.swift", "1");
    await setMarker("testflight", base, 25 * HOUR);
    await setMarker("mac-release", base, 25 * HOUR);
    const head = await commitWithNote("apple/a.swift", "2", "Fixed-1.yaml");
    const out = decide(head);
    expect(starts(out, "testflight")).toBe(1);
    expect(starts(out, "mac")).toBe(1);
    expect(out).toContain("with a new release note");
  });

  it("a note with no apple/ change (a server-only fragment) starts nothing", async () => {
    const base = await commit("apple/a.swift", "1");
    await setMarker("testflight", base, 25 * HOUR);
    await setMarker("mac-release", base, 25 * HOUR);
    const head = await commitWithNote("server/src/a.ts", "2", "Changed-1.yaml");
    const out = decide(head);
    expect(starts(out, "testflight")).toBe(0);
    expect(starts(out, "mac")).toBe(0);
    expect(out).not.toContain("not due");
  });

  it("a note the marker already had does not count", async () => {
    const shipped = await commitWithNote("apple/a.swift", "1", "Changed-1.yaml");
    await setMarker("testflight", shipped, 25 * HOUR);
    await setMarker("mac-release", shipped, 25 * HOUR);
    const head = await commit("apple/a.swift", "2");
    const out = decide(head);
    expect(starts(out, "testflight")).toBe(0);
    expect(starts(out, "mac")).toBe(0);
  });

  it("logs the skip once per sha, not on every tick", async () => {
    const base = await commit("apple/a.swift", "1");
    await setMarker("testflight", base, 25 * HOUR);
    await setMarker("mac-release", base, 25 * HOUR); // both hooks skip: nothing starts in this live tick
    const head = await commit("apple/a.swift", "2");
    const live = { DRY_RUN: "0" };
    expect(decide(head, live)).toContain("testflight not due at");
    expect(decide(head, live)).not.toContain("testflight not due at");
    const next = await commit("apple/a.swift", "3");
    expect(decide(next, live)).toContain("testflight not due at");
  }, 30_000);

  it("logs a held release once per sha, and on every DRY_RUN", async () => {
    const base = await commit("apple/a.swift", "1");
    await setMarker("testflight", base, 11 * HOUR);
    await setMarker("mac-release", base, 11 * HOUR);
    const head = await commitWithNote("apple/a.swift", "2", "Changed-1.yaml");
    const live = { DRY_RUN: "0" };
    expect(decide(head, live)).toContain("testflight due");
    expect(decide(head, live)).not.toContain("testflight due");
    expect(decide(head)).toContain("testflight due");
    const next = await commit("apple/a.swift", "3");
    expect(decide(next, live)).toContain("testflight due");
  }, 30_000);

  it("starts the first release (no marker) when the machine is free", async () => {
    const head = await commit("apple/a.swift", "1");
    expect(starts(decide(head), "testflight")).toBe(1);
  });

  it("waits while no slot is free", async () => {
    const head = await commit("apple/a.swift", "1");
    await writeStub(75);
    const out = decide(head);
    expect(starts(out, "testflight")).toBe(0);
    expect(out).toContain("the Apple slot or the factory test slots are busy");
  });

  const startsAt = (out: string, hook: string, sha: string) =>
    out.includes(`${hook} DRY_RUN would start: make `) &&
    out
      .split("\n")
      .some((l) => l.includes(`${hook} DRY_RUN`) && l.includes(`at ${sha.slice(0, 12)} `));

  // A marker 13 h old, then a green commit with a release note, then a head with another apple/ change and note.
  async function markerGreenHead() {
    const base = await commit("apple/a.swift", "1");
    await setMarker("testflight", base, 25 * HOUR);
    await setMarker("mac-release", base, 25 * HOUR);
    const parent = await commitWithNote("apple/a.swift", "2", "Changed-1.yaml");
    const head = await commitWithNote("apple/a.swift", "3", "Changed-2.yaml");
    return { base, parent, head };
  }

  it("releases the green parent of a red head, and of a head without a run", async () => {
    const { base, parent, head } = await markerGreenHead();
    for (const headRuns of [[[head, "push", "failure"] as Run], []]) {
      await writeRuns([base, "schedule", "success"], [parent, "push", "success"], ...headRuns);
      const out = decide(head);
      expect(startsAt(out, "testflight", parent)).toBe(true);
      expect(startsAt(out, "mac", parent)).toBe(true);
    }
  }, 30_000);

  it("a green push does not clear a red one before it, a full run does", async () => {
    const { base, parent, head } = await markerGreenHead();
    const runs: Run[] = [
      [base, "schedule", "success"],
      [parent, "push", "failure"],
      [head, "push", "success"],
    ];
    await writeRuns(...runs);
    const out = decide(head);
    expect(starts(out, "testflight") + starts(out, "mac")).toBe(0);
    expect(out).toContain("testflight due but no green Apple run");
    await writeRuns(...runs, [head, "workflow_dispatch", "success"]);
    expect(startsAt(decide(head), "testflight", head)).toBe(true);
  }, 30_000);

  it("a run dropped while it waited is neither green nor red", async () => {
    const { base, parent, head } = await markerGreenHead();
    const between = [
      [base, "schedule", "success"],
      [parent, "push", "cancelled"],
      [head, "push", "success"],
    ] as Run[];
    await writeRuns(...between);
    await jobCount(0);
    expect(startsAt(decide(head), "testflight", head)).toBe(true);
    // the dropped head keeps its parent releasable
    await writeRuns(
      [base, "schedule", "success"],
      [parent, "push", "success"],
      [head, "push", "cancelled"],
    );
    expect(startsAt(decide(head), "testflight", parent)).toBe(true);
    // cancelled with jobs is red, and jobs that cannot be read start nothing
    await writeRuns(...between);
    await jobCount(5);
    expect(starts(decide(head), "testflight")).toBe(0);
    await writeJobsStub("exit 22");
    expect(decide(head)).toContain("no readable answer from GitHub");
  }, 30_000);

  it("does not take a nightly that chose no Mac job as proof of a commit", async () => {
    const { base, parent, head } = await markerGreenHead();
    await writeRuns([head, "schedule", "success"]);
    await noMacJobs();
    const out = decide(head);
    expect(starts(out, "testflight") + starts(out, "mac")).toBe(0);
    expect(out).toContain("testflight due but no green Apple run");
    // it clears no red run of its commit either
    await writeRuns(
      [base, "workflow_dispatch", "success"],
      [parent, "push", "success"],
      [head, "workflow_dispatch", "failure"],
      [head, "schedule", "success"],
    );
    expect(startsAt(decide(head), "testflight", parent)).toBe(true);
    await writeJobsStub("exit 22");
    expect(decide(head)).toContain("no readable answer from GitHub");
  }, 30_000);

  it("takes a batch run's commit from its name, not the tip GitHub files it under", async () => {
    const { base, parent, head } = await markerGreenHead();
    const title = (sha: string) => `CI full run of ${sha}`;
    await writeRuns(
      [base, "schedule", "success"],
      [head, "workflow_dispatch", "success", title(parent)],
    );
    expect(startsAt(decide(head), "testflight", parent)).toBe(true);
    // a red batch of the head, filed under a later tip, keeps the head unreleased
    await writeRuns(
      [base, "schedule", "success"],
      [head, "workflow_dispatch", "success", title(parent)],
      [parent, "workflow_dispatch", "failure", title(head)],
    );
    expect(startsAt(decide(head), "testflight", parent)).toBe(true);
    // only a dispatch's name is read: a pull request's title is somebody's words
    await writeRuns([base, "schedule", "success"], [parent, "push", "success", title(head)]);
    expect(startsAt(decide(head), "testflight", parent)).toBe(true);
  }, 30_000);

  it("ignores a batch run whose name is not a whole commit id", async () => {
    const { base, parent, head } = await markerGreenHead();
    await writeRuns(
      [base, "schedule", "success"],
      [parent, "push", "success"],
      [head, "workflow_dispatch", "success", "CI full run of some-branch"],
    );
    expect(startsAt(decide(head), "testflight", parent)).toBe(true);
  });

  it("only the newest run of a sha counts", async () => {
    const { base, parent, head } = await markerGreenHead();
    await writeRuns(
      [base, "schedule", "success"],
      [parent, "push", "success"],
      [head, "push", "success"],
      [head, "schedule", "failure"],
    );
    expect(startsAt(decide(head), "testflight", parent)).toBe(true);
  });

  it("starts nothing while GitHub is silent or answers nonsense", async () => {
    const { head } = await markerGreenHead();
    for (const body of ["exit 22", 'echo \'{"message":"rate limited"}\'', "true"]) {
      await writeRunsStub(body);
      const out = decide(head);
      expect(starts(out, "testflight") + starts(out, "mac")).toBe(0);
      expect(out).toContain("testflight due but no green Apple run");
      expect(out).toContain("no readable answer from GitHub");
    }
  }, 30_000);

  it("starts nothing when every commit since the marker is red", async () => {
    const { base, parent, head } = await markerGreenHead();
    await writeRuns(
      [base, "schedule", "success"],
      [parent, "push", "failure"],
      [head, "push", "failure"],
    );
    const out = decide(head);
    expect(starts(out, "testflight") + starts(out, "mac")).toBe(0);
    expect(out).toContain("testflight due but no green Apple run");
  });

  it("never releases a sha behind the marker", async () => {
    const old = await commit("apple/a.swift", "0");
    const { head } = await markerGreenHead();
    await writeRuns([old, "schedule", "success"]);
    const out = decide(head);
    expect(starts(out, "testflight") + starts(out, "mac")).toBe(0);
    expect(out).toContain("no commit since the last release has green Apple tests");
  });

  it("rebuilds the marker's own sha weekly while the head is red", async () => {
    const base = await commit("apple/a.swift", "1");
    await setMarker("testflight", base, 8 * 24 * HOUR);
    const head = await commit("apple/a.swift", "2");
    await writeRuns([base, "schedule", "success"], [head, "push", "failure"]);
    // the head is due by the weekly fallback; the marker's own sha by the weekly rebuild
    expect(startsAt(decide(head), "testflight", base)).toBe(true);
  });

  it("files one Issue after 48 hours without a green run", async () => {
    const { base, head } = await markerGreenHead();
    await writeFile(join(home, "release.env"), "TESTFLIGHT=1\n");
    await writeRuns([base, "schedule", "failure"], [head, "push", "failure"]);
    const calls = join(dir, "issue-calls");
    await writeFile(
      join(dir, "factory-stub"),
      `#!/bin/sh\n[ "$1" = issue ] && echo "$@" >> "${calls}"\nexit 0\n`,
    );
    const live = { DRY_RUN: "0" };
    const since = join(home, "testflight-no-green-since");
    decide(head, live);
    expect(await Bun.file(calls).exists()).toBe(false);
    const past = new Date(Date.now() - 49 * HOUR * 1000);
    await utimes(since, past, past);
    decide(head); // DRY_RUN files nothing
    expect(await Bun.file(calls).exists()).toBe(false);
    decide(head, live);
    decide(head, live);
    const filed = (await readFile(calls, "utf8")).trim().split("\n");
    expect(filed).toHaveLength(1);
    expect(filed[0]).toContain(`--key iris-no-green-apple-testflight-${base.slice(0, 12)}`);
    await setMarker("testflight", head, 25 * HOUR); // released by hand: nothing is due
    decide(head, live);
    expect(await Bun.file(since).exists()).toBe(false);
  }, 30_000);

  it("asks for the apple class, so a running Apple job closes the gate", async () => {
    const head = await commit("apple/a.swift", "1");
    // busy only for a name ending -apple, as the factory's class is
    await writeFile(
      join(dir, "factory-stub"),
      '#!/bin/sh\ncase "$4" in *-apple) exit 75 ;; esac\nexit 0\n',
    );
    expect(starts(decide(head), "testflight")).toBe(0);
  });
});

describe.skipIf(!ready || !Bun.which("perl"))("release-hooks start", () => {
  const LAUNCHD_PATH = "/usr/bin:/bin"; // the poller's LaunchAgent PATH, less the user dirs

  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "release-hooks-start-"));
    home = join(dir, "home");
    app = join(dir, "app");
    await mkdir(home, { recursive: true });
    await mkdir(join(dir, "Library", "Logs"), { recursive: true });
    await mkdir(app, { recursive: true });
    await writeFile(join(home, "release.env"), "MAC_RELEASE=1\n");
    git("init", "-q");
    await writeFile(join(app, "Makefile"), "mac-release:\n\t@true\n");
    await writeFile(join(dir, "factory-stub"), "#!/bin/sh\nexit 0\n");
    await chmod(join(dir, "factory-stub"), 0o755);
    // A stand-in for jobrun: records the PATH the job runs with.
    await writeFile(
      join(dir, "jobrun-stub"),
      `#!/bin/sh\nprintf '%s' "$PATH" > "${dir}/jobrun-path"\n`,
    );
    await chmod(join(dir, "jobrun-stub"), 0o755);
    await jobCount(3);
    await allGreen();
  });
  afterEach(() => rm(dir, { recursive: true, force: true }));

  const logFile = () => join(dir, "Library", "Logs", "iris-release-mac.log");

  async function waitFor(file: string) {
    for (let i = 0; i < 100; i++) {
      if (await Bun.file(file).exists()) return;
      await Bun.sleep(100);
    }
    throw new Error(`${file} never appeared`);
  }

  // Runs the tick the way the poller's jobrun does: in a process group of its own that is SIGKILLed the moment the script exits.
  function tickThenKillGroup(sha: string) {
    return run(
      [
        "perl",
        "-MPOSIX",
        "-e",
        "POSIX::setsid(); system(@ARGV); kill 9, -$$",
        "--",
        "zsh",
        SCRIPT,
        sha,
      ],
      {
        env: {
          PATH: LAUNCHD_PATH,
          HOME: dir,
          RELEASE_HOME: home,
          APP_DIR: app,
          FACTORY_BIN: join(dir, "factory-stub"),
          JOBRUN_BIN: join(dir, "jobrun-stub"),
          APPLE_RUNS_BIN: join(dir, "runs-stub"),
          APPLE_JOBS_BIN: join(dir, "jobs-stub"),
        },
      },
    );
  }

  it("gives the job /usr/sbin (spctl) when the poller's PATH has none", async () => {
    const head = await commit("apple/a.swift", "1");
    tickThenKillGroup(head);
    await waitFor(join(dir, "jobrun-path"));
    expect((await readFile(join(dir, "jobrun-path"), "utf8")).split(":")).toContain("/usr/sbin");
  });

  it("the detached job survives the poller killing the script's process group", async () => {
    const head = await commit("apple/a.swift", "1");
    const r = tickThenKillGroup(head);
    await waitFor(join(dir, "jobrun-path"));
    const log = await readFile(logFile(), "utf8");
    expect(log).toContain("release: mac: detached job started");
    expect(String(r.stdout)).toContain("mac detached job started (confirmed in its log)");
    expect(String(r.stdout)).not.toContain("NOT");
  });

  it("says so when the detached job cannot be set up", async () => {
    const head = await commit("apple/a.swift", "1");
    await rm(join(dir, "Library"), { recursive: true });
    await writeFile(join(dir, "Library"), "not a directory"); // the log cannot be opened
    const r = tickThenKillGroup(head);
    expect(String(r.stdout)).toContain("mac NOT started");
    expect(String(r.stdout)).not.toContain("confirmed");
  });
});

describe.skipIf(!ready)("release-hooks --run", () => {
  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "release-hooks-run-"));
    home = join(dir, "home");
    app = join(dir, "app");
    await mkdir(home, { recursive: true });
    await mkdir(app, { recursive: true });
    git("init", "-q");
    // A stand-in for apple-slot: records the slot run limit and the step the build gets.
    await mkdir(join(app, "scripts"), { recursive: true });
    await writeFile(
      join(app, "scripts", "apple-slot"),
      `#!/bin/sh\nprintf '%s' "$FACTORY_SLOT_RUN_MS" > "${dir}/slot-run-ms"\nprintf '%s' "$IRIS_APPLE_STEP" > "${dir}/step"\n`,
    );
    await chmod(join(app, "scripts", "apple-slot"), 0o755);
  });
  afterEach(() => rm(dir, { recursive: true, force: true }));

  it("lifts factory's 30 min slot run limit above the build's own timeout (rc 124 at 33 min)", async () => {
    const head = await commit("apple/a.swift", "1");
    const r = run(["zsh", SCRIPT, "--run", "mac", head], {
      env: { ...process.env, RELEASE_HOME: home, APP_DIR: app },
      stdout: "ignore",
      stderr: "ignore",
    });
    expect(r.exitCode).toBe(0);
    expect(Number(await readFile(join(dir, "slot-run-ms"), "utf8"))).toBeGreaterThan(2400 * 1000);
    expect(await readFile(join(dir, "step"), "utf8")).toBe("release-mac");
  });
});
