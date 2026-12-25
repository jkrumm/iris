#!/usr/bin/env bun
// A checkout stamps every file with "now", so xcodebuild compiles the project again despite a restored DerivedData. This gives each tracked
// file and directory whose git content is unchanged the time the restored build saw, and every other one the current time. The record sits
// in the cached build folder and is written before the build, so it is what the products were built from. Whole seconds: exact to set again.
// Usage (the repo root as cwd): bun scripts/ci-mtimes.ts <record.json>
import { mkdirSync, readFileSync, utimesSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";

type Entry = { sha: string; mtime: number };
type Mtimes = Record<string, Entry>;

export function restoreMtimes(root: string, recordPath: string, now: number) {
  let previous: Mtimes = {};
  try {
    previous = JSON.parse(readFileSync(recordPath, "utf8")) as Mtimes;
  } catch {
    // No record (cold cache): everything gets the current time, as a checkout would.
  }
  // -t lists directories too: their tree hash changes with any file below, and a folder resource is an input as a whole.
  const list = Bun.spawnSync(["git", "ls-tree", "-r", "-t", "-z", "HEAD"], { cwd: root });
  if (list.exitCode !== 0) throw new Error(`git ls-tree failed: ${list.stderr.toString()}`);
  const next: Mtimes = {};
  let kept = 0;
  for (const line of list.stdout.toString().split("\0")) {
    const [meta, path] = line.split("\t");
    if (!meta || !path) continue;
    const [mode, , sha] = meta.split(" ");
    // Symlinks (utimes would stamp the target) and submodules stay as checked out.
    if (mode === "120000" || mode === "160000" || !sha) continue;
    const same = previous[path]?.sha === sha ? previous[path] : undefined;
    const mtime = same?.mtime ?? now;
    utimesSync(join(root, path), mtime, mtime);
    next[path] = { sha, mtime };
    if (same) kept++;
  }
  mkdirSync(dirname(recordPath), { recursive: true });
  writeFileSync(recordPath, JSON.stringify(next));
  return { kept, total: Object.keys(next).length };
}

if (import.meta.main) {
  const record = process.argv[2];
  if (!record) throw new Error("usage: bun scripts/ci-mtimes.ts <record.json>");
  const { kept, total } = restoreMtimes(process.cwd(), record, Math.floor(Date.now() / 1000));
  console.log(`ci-mtimes: ${kept} of ${total} paths keep the time of the restored build`);
}
