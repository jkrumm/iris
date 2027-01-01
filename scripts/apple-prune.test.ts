import { afterEach, beforeEach, expect, it } from "bun:test";
import {
  chmodSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  realpathSync,
  rmSync,
  symlinkSync,
  utimesSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const source = new URL("./apple-prune.ts", import.meta.url).pathname;

let repo = "";
beforeEach(() => {
  repo = realpathSync(mkdtempSync(join(tmpdir(), "apple-prune-")));
  Bun.spawnSync(["git", "-C", repo, "init", "-q"]);
});
afterEach(() => rmSync(repo, { recursive: true, force: true }));

/** A checkout with 1 MiB in each of its two kinds of build dir, last built `age` hours ago. */
function checkout(path: string, age: number) {
  const dirs = ["apple/.dd.noindex", "apple/Packages/A/.build"].map((d) => join(repo, path, d));
  const when = new Date(Date.now() - age * 3_600_000);
  for (const dir of dirs) {
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "out"), new Uint8Array(1024 * 1024));
    utimesSync(join(dir, "out"), when, when);
    utimesSync(dir, when, when);
  }
  return () => dirs.map((dir) => existsSync(dir));
}

/** Runs the script from the checkout at `path`, with room for `mib` MiB of worktree build output. */
function prune(path: string, mib: number) {
  mkdirSync(join(repo, path, "scripts"), { recursive: true });
  copyFileSync(source, join(repo, path, "scripts", "apple-prune.ts"));
  const run = Bun.spawnSync(["bun", join(repo, path, "scripts", "apple-prune.ts")], {
    env: { ...Bun.env, IRIS_APPLE_KEEP_GIB: String(mib / 1024) },
  });
  expect(run.exitCode).toBe(0);
}

const wt = (name: string) => join(".claude", "worktrees", name);

it("keeps its own and the newest that fit, and never the main checkout's", () => {
  const main = checkout(".", 100);
  const own = checkout(wt("own"), 50);
  const newer = checkout(wt("newer"), 1);
  const older = checkout(wt("older"), 2);
  prune(wt("own"), 5);
  expect([main(), own(), newer(), older()]).toEqual([
    [true, true],
    [true, true],
    [true, true],
    [false, false],
  ]);
});

it("trims the others when one holds a dangling link", () => {
  const broken = checkout(wt("broken"), 1);
  symlinkSync("nowhere", join(repo, wt("broken"), "apple/.dd.noindex", "dangling"));
  const older = checkout(wt("older"), 2);
  prune(".", 3);
  expect([broken(), older()]).toEqual([
    [true, true],
    [false, false],
  ]);
});

it("counts a worktree it could not remove against the budget", () => {
  checkout(wt("newest"), 1);
  const stuck = checkout(wt("stuck"), 2);
  const older = checkout(wt("older"), 3);
  rmSync(join(repo, wt("older"), "apple/Packages"), { recursive: true });
  const locked = join(repo, wt("stuck"), "apple/.dd.noindex");
  chmodSync(locked, 0o500);
  try {
    prune(".", 3.5);
    expect(stuck()[0]).toBe(true);
    expect(older()[0]).toBe(false);
  } finally {
    chmodSync(locked, 0o700);
  }
});

it("trims the others when one cannot be listed", () => {
  mkdirSync(join(repo, wt("unlisted"), "apple"), { recursive: true });
  writeFileSync(join(repo, wt("unlisted"), "apple/Packages"), "not a directory");
  const older = checkout(wt("older"), 2);
  prune(".", 0);
  expect(older()).toEqual([false, false]);
});

it("keeps a worktree a process works in", async () => {
  const used = checkout(wt("used"), 2);
  const proc = Bun.spawn(["bash", "-c", "sleep 30; true", join(repo, wt("used"), "apple", "x")]);
  try {
    prune(".", 0);
    expect(used()).toEqual([true, true]);
  } finally {
    proc.kill();
    await proc.exited;
  }
});
