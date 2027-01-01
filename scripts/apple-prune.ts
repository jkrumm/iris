// Trims the Apple build output of the factory worktrees (disk budget of this checkout). apple-slot runs it after every Apple
// run on the mini, still inside the slot, so no other Apple job is writing. All of it is rebuildable.
//
//   bun scripts/apple-prune.ts      IRIS_APPLE_KEEP_GIB (default 3): what the worktrees' build dirs may keep together
//
// The checkout it runs from is always kept, then the other worktrees newest build first while they fit; the rest lose
// apple/.dd.noindex and apple/Packages/*/.build. The main checkout is never touched, nor a worktree a process works in.
import { existsSync, lstatSync, readdirSync, rmSync } from "node:fs";
import { basename, dirname, join } from "node:path";

const here = join(import.meta.dir, "..");

/** The command's stdout; an exit code outside `ok` is a failure, never an empty answer. */
function out(cmd: string[], ok = [0]) {
  const run = Bun.spawnSync(cmd);
  if (!ok.includes(run.exitCode ?? -1))
    throw new Error(`${cmd.join(" ")}: ${run.stderr.toString()}`);
  return run.stdout.toString().trim();
}

const list = (dir: string) => (existsSync(dir) ? readdirSync(dir) : []);

function buildDirs(checkout: string) {
  const packages = join(checkout, "apple", "Packages");
  return [
    join(checkout, "apple", ".dd.noindex"),
    ...list(packages).map((name) => join(packages, name, ".build")),
  ].filter((path) => existsSync(path));
}

/** When the dir was last built: its own mtime or a direct child's (a dangling link counts as itself). */
const builtAt = (dir: string) =>
  Math.max(...[dir, ...list(dir).map((name) => join(dir, name))].map((p) => lstatSync(p).mtimeMs));

const kib = (dir: string) => Number(out(["du", "-sk", dir]).split("\t")[0]);

/** A build or a running app whose command line names the worktree's apple/ (pgrep takes a regex). */
const busy = (checkout: string) =>
  out(["pgrep", "-f", join(checkout, "apple/").replace(/[.+*?^$()[\]{}|\\]/g, "\\$&")], [0, 1]) !==
  "";

const common = out(["git", "-C", here, "rev-parse", "--path-format=absolute", "--git-common-dir"]);
const worktrees = join(dirname(common), ".claude", "worktrees");
const keep = Number(Bun.env["IRIS_APPLE_KEEP_GIB"] || 3) * 1024 * 1024;
if (!(keep >= 0))
  throw new Error(`IRIS_APPLE_KEEP_GIB is not a size: ${Bun.env["IRIS_APPLE_KEEP_GIB"]}`);

const found = list(worktrees)
  .map((name) => join(worktrees, name))
  .flatMap((checkout) => {
    const current = basename(checkout) === basename(here) && dirname(here) === worktrees;
    let dirs: string[] = [];
    try {
      dirs = buildDirs(checkout);
      if (dirs.length === 0) return [];
      const size = dirs.reduce((sum, dir) => sum + kib(dir), 0);
      return [{ checkout, dirs, current, size, built: Math.max(...dirs.map(builtAt)) }];
    } catch (error) {
      // Unmeasured counts as over budget: trimmed unless in use, and whatever stays leaves no room.
      console.error(`apple-prune: ${basename(checkout)}: not measured: ${String(error)}`);
      return [{ checkout, dirs, current, size: keep + 1, built: 0 }];
    }
  })
  .sort((a, b) => Number(b.current) - Number(a.current) || b.built - a.built);

/** Removes a worktree's build output. False when it stays: in use, or the check or the removal failed. */
function trim({ checkout, dirs, size }: (typeof found)[number]) {
  try {
    // No dirs: they could not even be listed, so nothing is removed.
    if (dirs.length === 0 || busy(checkout)) return false;
    for (const dir of dirs) rmSync(dir, { recursive: true, force: true });
    console.log(
      `apple-prune: ${basename(checkout)}: ${(size / 1024 / 1024).toFixed(1)} GiB of build output removed`,
    );
    return true;
  } catch (error) {
    console.error(`apple-prune: ${basename(checkout)}: not trimmed: ${String(error)}`);
    return false;
  }
}

// Whatever stays counts against the budget, whether it fitted or could not be removed.
let kept = 0;
for (const w of found) {
  if (!w.current && kept + w.size > keep && trim(w)) continue;
  kept += w.size;
}
