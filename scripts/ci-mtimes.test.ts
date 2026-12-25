import { afterAll, expect, test } from "bun:test";
import { mkdtempSync, rmSync, statSync, utimesSync, writeFileSync, mkdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { restoreMtimes } from "./ci-mtimes";

const root = mkdtempSync(join(tmpdir(), "ci-mtimes-"));
afterAll(() => rmSync(root, { recursive: true, force: true }));

const git = (...args: string[]) => {
  const run = Bun.spawnSync(
    ["git", "-c", "user.name=t", "-c", "user.email=t@example.com", ...args],
    {
      cwd: root,
    },
  );
  expect(run.exitCode).toBe(0);
};
const mtime = (path: string) => statSync(join(root, path)).mtimeMs;

test("unchanged content gets the recorded time again, changed content a new one", () => {
  git("init", "-q");
  mkdirSync(join(root, "src"));
  writeFileSync(join(root, "src/same.swift"), "a");
  writeFileSync(join(root, "src/edit.swift"), "a");
  git("add", ".");
  git("commit", "-qm", "one");
  const record = join(root, "dd/mtimes.json");
  expect(restoreMtimes(root, record, 1000).kept).toBe(0);

  writeFileSync(join(root, "src/edit.swift"), "b");
  git("commit", "-qam", "two");
  // A fresh checkout: every time is new.
  utimesSync(join(root, "src/same.swift"), 5000, 5000);
  expect(restoreMtimes(root, record, 2000).kept).toBe(1);
  expect(mtime("src/same.swift")).toBe(1_000_000);
  expect(mtime("src/edit.swift")).toBe(2_000_000);
  expect(mtime("src")).toBe(2_000_000);
  // A loaded host takes seconds per git process.
}, 30_000);
