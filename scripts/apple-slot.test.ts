import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import {
  chmodSync,
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  utimesSync,
  writeFileSync,
  readdirSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const source = new URL("./apple-slot", import.meta.url).pathname;

let dir = "";
let repo = "";
beforeEach(async () => {
  dir = mkdtempSync(join(tmpdir(), "apple-slot-"));
  repo = join(dir, "repo");
  mkdirSync(join(repo, "scripts"), { recursive: true });
  copyFileSync(source, join(repo, "scripts", "apple-slot"));
  chmodSync(join(repo, "scripts", "apple-slot"), 0o755);
  copyFileSync(
    new URL("./xcb-retry", import.meta.url).pathname,
    join(repo, "scripts", "xcb-retry"),
  );
  writeFileSync(join(repo, "a.swift"), "let a = 1\n");
  // A stand-in for `factory slot run --name <n> -- <cmd>`: notes <n>, waits SLOT_WAIT s for the grant, then runs <cmd>.
  // SLOT_FULL=1 is the real one's "no slot in time": exit 75, <cmd> never runs.
  mkdirSync(join(dir, "bin"));
  writeFileSync(
    join(dir, "bin", "factory"),
    [
      "#!/usr/bin/env bash",
      `echo "$4" >> "${dir}/names"`,
      'while [ "$1" != "--" ]; do shift; done; shift',
      'sleep "${SLOT_WAIT:-0}"',
      '[ -z "${SLOT_FULL:-}" ] || exit 75',
      'exec "$@"',
    ].join("\n"),
    { mode: 0o755 },
  );
  await git("init", "-q");
  await git("add", "-A");
  await git("commit", "-q", "-m", "init");
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

/** Runs git in the test repo. */
function git(...args: string[]) {
  return Bun.spawn(
    ["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.com", ...args],
    { stdout: "ignore", stderr: "ignore" },
  ).exited;
}

/** Starts `apple-slot bash -c <body>` with the test's repo, memo, wait log and stand-in factory. */
function start(body: string, env: Record<string, string> = {}) {
  return Bun.spawn(["bash", join(repo, "scripts", "apple-slot"), "bash", "-c", body], {
    env: {
      ...Bun.env,
      PATH: `${join(dir, "bin")}:${Bun.env["PATH"]}`,
      CI: "",
      IRIS_APPLE_SLOT: "",
      APPLE_WAIT_LOG: join(dir, "wait.log"),
      IRIS_APPLE_MEMO: join(dir, "memo"),
      FACTORY_ROLE: "lead",
      IRIS_APPLE_FAILS: "99", // the worktree budget has its own describe below
      RC: "0",
      ...env,
    } as Record<string, string>,
    stdout: "pipe",
    stderr: "pipe",
  });
}

/** Runs `apple-slot bash -c <body>`; the body appends to `runs` so a skipped run shows. */
async function run(rc: number, env: Record<string, string> = {}, tag = "run") {
  const body = `echo ${tag} >> "${dir}/runs"; echo boom; exit $RC`;
  const proc = start(body, { RC: String(rc), ...env });
  const code = await proc.exited;
  const out = (await new Response(proc.stdout).text()) + (await new Response(proc.stderr).text());
  let runs = 0;
  try {
    runs = readFileSync(join(dir, "runs"), "utf8").trim().split("\n").length;
  } catch {}
  return { code, runs, out, pid: proc.pid };
}

/** The wait log's lines, oldest first. */
function waitLog(): string[] {
  try {
    return readFileSync(join(dir, "wait.log"), "utf8").trim().split("\n");
  } catch {
    return [];
  }
}

describe("apple-slot wait log", () => {
  it("queues for the factory's apple class and logs queued, then waited, once granted", async () => {
    const r = await run(0);
    expect(r.code).toBe(0);
    expect(r.out).toMatch(/waited [01]s for the Apple slot/);
    expect(readFileSync(join(dir, "names"), "utf8")).toBe("iris-apple\n");
    const lines = waitLog();
    expect(lines).toHaveLength(2);
    expect(lines[0]).toContain("iris-apple pid=" + r.pid + " queued");
    expect(lines[1]).toMatch(new RegExp("iris-apple pid=" + r.pid + " waited=[01]s$"));
  });

  it("counts the seconds until the slot is granted", async () => {
    const r = await run(0, { SLOT_WAIT: "2" });
    expect(r.code).toBe(0);
    expect(waitLog()[1]).toMatch(/waited=[2-9]s$/);
  });

  it("leaves a queued line and no waited line for a run that gets no slot", async () => {
    const r = await run(0, { SLOT_FULL: "1" });
    expect(r).toMatchObject({ code: 75, runs: 0 });
    expect(waitLog()).toHaveLength(1);
    expect(waitLog()[0]).toContain("queued");
  });
});

describe("apple-slot memo of a failed run", () => {
  it("refuses the same failing run on the same tree, with the log", async () => {
    expect(await run(65)).toMatchObject({ code: 65, runs: 1 });
    const again = await run(65);
    expect(again).toMatchObject({ code: 76, runs: 1 });
    expect(again.out).toContain("already failed");
    expect(again.out).toContain("boom");
  });

  it("runs again once the tree changes, tracked or untracked", async () => {
    await run(65);
    writeFileSync(join(repo, "b.swift"), "let b = 2\n");
    expect(await run(65)).toMatchObject({ code: 65, runs: 2 });
    writeFileSync(join(repo, "a.swift"), "let a = 3\n");
    expect(await run(65)).toMatchObject({ code: 65, runs: 3 });
  });

  it("sees a same-size rewrite in the timestamp tick the index was written in", async () => {
    // Pins file and index to one instant; ctime cannot be set, so git is told to ignore it.
    const tick = new Date(Date.now() - 60_000);
    const pin = (path: string) => utimesSync(join(repo, path), tick, tick);
    await git("config", "core.trustctime", "false");
    pin("a.swift");
    await git("update-index", "--refresh");
    pin(".git/index");
    await run(65);
    writeFileSync(join(repo, "a.swift"), "let a = 3\n");
    pin("a.swift");
    expect(await run(65)).toMatchObject({ code: 65, runs: 2 });
  });

  it("keys on the command too: another run on the same tree is not refused", async () => {
    await run(65);
    expect(await run(65, {}, "other")).toMatchObject({ code: 65, runs: 2 });
  });

  it("keeps the remembered log when a rerun finds no slot", async () => {
    await run(65);
    await run(75, { IRIS_APPLE_RERUN: "1" });
    const again = await run(65);
    expect(again.code).toBe(76);
    expect(again.out).toContain("boom");
  });

  it("runs again with IRIS_APPLE_RERUN=1", async () => {
    await run(65);
    expect(await run(65, { IRIS_APPLE_RERUN: "1" })).toMatchObject({ code: 65, runs: 2 });
  });

  it("forgets a failure once the run passes", async () => {
    await run(65);
    expect(await run(0, { IRIS_APPLE_RERUN: "1" })).toMatchObject({ code: 0, runs: 2 });
    expect(await run(65)).toMatchObject({ code: 65, runs: 3 });
  });

  it("does not remember a missing slot (75) or a signal", async () => {
    await run(75);
    expect(await run(75)).toMatchObject({ code: 75, runs: 2 });
    await run(143);
    expect(await run(143)).toMatchObject({ code: 143, runs: 4 });
  });

  it("leaves a session without FACTORY_ROLE alone", async () => {
    await run(65, { FACTORY_ROLE: "" });
    expect(await run(65, { FACTORY_ROLE: "" })).toMatchObject({ code: 65, runs: 2 });
  });
});

describe("apple-slot failed-run budget of a worktree", () => {
  const budget = { IRIS_APPLE_FAILS: "1" };

  it("refuses any further run once the worktree spent its failed run, after a code change too", async () => {
    expect(await run(65, budget)).toMatchObject({ code: 65, runs: 1 });
    writeFileSync(join(repo, "a.swift"), "let a = 2\n");
    const again = await run(65, budget, "other");
    expect(again).toMatchObject({ code: 76, runs: 1 });
    expect(again.out).toContain("already spent");
    expect(again.out).toContain("boom");
  });

  it("refuses a passing command as well: the budget is the worktree's, not the command's", async () => {
    await run(65, budget);
    expect(await run(0, budget, "other")).toMatchObject({ code: 76, runs: 1 });
  });

  it("counts a failed run only: a pass leaves the budget whole", async () => {
    expect(await run(0, budget)).toMatchObject({ code: 0, runs: 1 });
    expect(await run(65, budget)).toMatchObject({ code: 65, runs: 2 });
  });

  it("does not count a missing slot (75), a signal, no simulator device (70) or no command (127)", async () => {
    // one tag each: the same command on the same tree would meet the tree memo before the budget
    for (const rc of [75, 143, 70, 127]) await run(rc, budget, "rc" + rc);
    expect(await run(65, budget, "other")).toMatchObject({ code: 65, runs: 5 });
  });

  it("allows IRIS_APPLE_FAILS failed runs", async () => {
    const two = { IRIS_APPLE_FAILS: "2" };
    await run(65, two);
    writeFileSync(join(repo, "a.swift"), "let a = 2\n");
    expect(await run(65, two)).toMatchObject({ code: 65, runs: 2 });
    writeFileSync(join(repo, "a.swift"), "let a = 3\n");
    expect(await run(65, two)).toMatchObject({ code: 76, runs: 2 });
  });

  it("runs with IRIS_APPLE_RERUN=1 and a pass gives the budget back", async () => {
    await run(65, budget);
    expect(await run(0, { ...budget, IRIS_APPLE_RERUN: "1" })).toMatchObject({ code: 0, runs: 2 });
    expect(await run(65, budget)).toMatchObject({ code: 65, runs: 3 });
  });

  it("leaves a session without FACTORY_ROLE alone", async () => {
    await run(65, { ...budget, FACTORY_ROLE: "" });
    expect(await run(65, { ...budget, FACTORY_ROLE: "" })).toMatchObject({ code: 65, runs: 2 });
  });
});

describe("apple-slot and a silent run", () => {
  it("stops it with its children, frees the slot and remembers no failure", async () => {
    // As under make: the watch's 74 becomes another exit code on the way up.
    const hang = `"${repo}/scripts/xcb-retry" --watch bash -c 'echo start; sleep 60 & echo $! > "${dir}/child"; wait' || exit 2`;
    const proc = start(hang, {
      XCB_STALL_SECONDS: "2",
      XCB_STALL_POLL: "1",
      XCB_KILL_GRACE: "0.2",
      XCB_FLUSH_PAUSE: "0.2",
    });
    expect(await proc.exited).toBe(74);
    const child = Number(readFileSync(join(dir, "child"), "utf8").trim());
    expect(() => process.kill(child, 0)).toThrow();
    const memo = readdirSync(join(dir, "memo")).filter((f) => /\.(fail|rc|log|new)$/.test(f));
    expect(memo).toEqual([]);
    expect(await run(0)).toMatchObject({ code: 0, runs: 1 });
  }, 30000);
});
