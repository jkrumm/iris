#!/usr/bin/env bun
/**
 * Nightly backup of `iris.db`, run by `launchd/com.jkrumm.iris-backup.plist.template` through `jobrun` (`make backup` runs one now).
 * `VACUUM INTO` writes a consistent dump while the server runs (the database is in WAL mode, so a file copy would miss commits),
 * the dump must pass `integrity_check` and hold the same memo count before it takes its dated name. Before that name, the share is
 * compared: a dump under half the share's newest dump's memos, or fewer local dumps than the share holds (up to 14), trips the guard;
 * tripped, the run writes and deletes nothing on the share and exits 1. The newest 14 dumps stay in `~/.iris/backups`, and that
 * directory is mirrored to the backups share. Restore: `docs/release-and-ops.md`.
 *
 * Env: `IRIS_DATA` (default `~/.iris/data`), `IRIS_BACKUP_DEST` (an rsync destination), `IRIS_BACKUP_ACCEPT=1` (skips the guard once).
 * Exit 0 ok, 1 any failed step or a tripped guard.
 */
import { Database } from "bun:sqlite";
import {
  chmodSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  renameSync,
  rmSync,
  statSync,
} from "node:fs";
import { homedir, tmpdir } from "node:os";
import { basename, join } from "node:path";

const KEEP = 14;
const DUMP_NAME = /^iris-\d{4}-\d{2}-\d{2}\.db$/;
const DEFAULT_DEST = "homelab:/mnt/hdd/backups/iris/";
const BUSY_TIMEOUT_MS = 10_000;

export interface BackupOptions {
  dataDir: string;
  backupDir: string;
  dest: string;
  now: Date;
  /** `IRIS_BACKUP_ACCEPT=1`: skips the guard once, for a wanted mass delete or a share whose newest dump alone is unreadable. */
  accept?: boolean;
}

export interface BackupResult {
  file: string;
  memos: number;
  kept: number;
  removed: number;
}

const RESTORE =
  "restore first (docs/release-and-ops.md, Restore): restore iris.db from a good dump, move ~/.iris/backups aside, copy the share's dumps back into it, then make backup";
const ACCEPT =
  "If the smaller database is wanted, or only the share's newest dump is unreadable: IRIS_BACKUP_ACCEPT=1 make backup";

const message = (error: unknown) => (error instanceof Error ? error.message : String(error));
const withSlash = (dest: string) => (dest.endsWith("/") ? dest : `${dest}/`);
const pad = (n: number) => String(n).padStart(2, "0");
/** The local calendar day: the job runs at night, local time. */
const day = (date: Date) =>
  `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;

function countMemos(db: Database): number {
  const row = db.query<{ n: number }, []>("SELECT count(*) AS n FROM memos").get();
  if (!row) throw new Error("counting memos returned no row");
  return row.n;
}

/** Writes the dump to `target` and returns the source's memo count right before and right after, the snapshot lying between. */
function dump(source: string, target: string): [number, number] {
  const db = new Database(source, { readonly: true });
  try {
    db.exec(`PRAGMA busy_timeout = ${BUSY_TIMEOUT_MS}`);
    const before = countMemos(db);
    db.query("VACUUM INTO ?").run(target);
    return [before, countMemos(db)];
  } finally {
    db.close();
  }
}

/** The memo count of a dump that passes `integrity_check`; throws otherwise. */
export function verifyDump(path: string): number {
  const db = new Database(path, { readonly: true });
  try {
    const rows = db.query<{ integrity_check: string }, []>("PRAGMA integrity_check").all();
    const verdict = rows.map((row) => row.integrity_check).join("; ");
    if (verdict !== "ok") throw new Error(`integrity_check of the dump: ${verdict}`);
    return countMemos(db);
  } finally {
    db.close();
  }
}

/** The dump names on the share, oldest first. A destination that does not exist yet is an empty share; any other listing failure throws. */
function listShare(dest: string): string[] {
  const proc = Bun.spawnSync(["rsync", "--list-only", withSlash(dest)], {
    stdout: "pipe",
    stderr: "pipe",
  });
  if (proc.exitCode === 0) {
    return proc.stdout
      .toString()
      .split("\n")
      .map((line) => line.trim().split(/\s+/).at(-1) ?? "")
      .filter((name) => DUMP_NAME.test(name))
      .toSorted();
  }
  const stderr = proc.stderr.toString().trim();
  if (stderr.includes("No such file or directory")) return [];
  throw new Error(
    `listing the share: rsync exited ${proc.exitCode}: ${stderr.replaceAll("\n", "; ")}`,
  );
}

/** The memo count of one dump on the share, read through a scratch copy; throws when it cannot be copied or does not pass `integrity_check`. */
function shareMemos(dest: string, name: string): number {
  const scratch = mkdtempSync(join(tmpdir(), "iris-backup-share-"));
  try {
    const proc = Bun.spawnSync(["rsync", "-a", `${withSlash(dest)}${name}`, `${scratch}/`], {
      stdout: "pipe",
      stderr: "pipe",
    });
    if (proc.exitCode !== 0) {
      const reason = proc.stderr.toString().trim().replaceAll("\n", "; ");
      throw new Error(`rsync exited ${proc.exitCode}: ${reason}`);
    }
    return verifyDump(join(scratch, name));
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
}

/** Why the newest dump on the share forbids this run, or undefined. */
function newestTrip(memos: number, newest: string, dest: string): string | undefined {
  let newestMemos: number;
  try {
    newestMemos = shareMemos(dest, newest);
  } catch (error) {
    return `the share's newest dump ${newest} cannot be read: ${message(error)}`;
  }
  if (memos * 2 >= newestMemos) return undefined;
  return `the new dump holds ${memos} memos, the share's newest ${newest} holds ${newestMemos}`;
}

/** The message of a run that must not write to the share, or undefined. `localCount` is the number of dumps this run leaves here, the new one included. */
function guardTrip(
  memos: number,
  share: string[],
  localCount: number,
  dest: string,
): string | undefined {
  const newest = share.at(-1);
  const content = newest ? newestTrip(memos, newest, dest) : undefined;
  const expected = Math.min(share.length, KEEP);
  const missing =
    localCount < expected
      ? `${localCount} dumps here, ${expected} expected (the share holds ${share.length})`
      : undefined;
  const reasons = [content, missing].filter((reason) => reason !== undefined);
  if (reasons.length === 0) return undefined;
  // With dumps missing here, an accepted run would delete the share's: only a restore is offered.
  const wayOut = missing ? RESTORE : `${RESTORE}. ${ACCEPT}`;
  return `guard tripped, nothing written to the share: ${reasons.join("; ")}. ${wayOut}`;
}

/** Removes all but the newest `KEEP` dated dumps; other files stay. */
function prune(backupDir: string): { kept: number; removed: number } {
  const dumps = readdirSync(backupDir)
    .filter((name) => DUMP_NAME.test(name))
    .toSorted()
    .toReversed();
  const old = dumps.slice(KEEP);
  for (const name of old) rmSync(join(backupDir, name));
  return { kept: dumps.length - old.length, removed: old.length };
}

function mirror(backupDir: string, dest: string): void {
  const proc = Bun.spawnSync(["rsync", "-a", "--delete", `${backupDir}/`, dest], {
    stdout: "pipe",
    stderr: "pipe",
  });
  if (proc.exitCode !== 0) {
    const reason = proc.stderr.toString().trim().replaceAll("\n", "; ");
    throw new Error(`rsync exited ${proc.exitCode}: ${reason}`);
  }
}

export function runBackup({
  dataDir,
  backupDir,
  dest,
  now,
  accept = false,
}: BackupOptions): BackupResult {
  mkdirSync(backupDir, { recursive: true, mode: 0o700 });
  const file = join(backupDir, `iris-${day(now)}.db`);
  // Dumped beside the final name, so a failed run leaves an earlier dump of the same day as it was.
  const partial = `${file}.partial`;
  // A killed run leaves its unverified copy behind; none of them may reach the share.
  for (const name of readdirSync(backupDir)) {
    if (name.includes(".db.partial")) rmSync(join(backupDir, name));
  }
  let memos: number;
  let listError: Error | undefined;
  try {
    const [before, after] = dump(join(dataDir, "iris.db"), partial);
    memos = verifyDump(partial);
    if (memos < Math.min(before, after) || memos > Math.max(before, after)) {
      throw new Error(`the dump holds ${memos} memos, the database ${before} to ${after}`);
    }
    if (!accept) {
      let share: string[] | undefined;
      try {
        share = listShare(dest);
      } catch (error) {
        listError = error instanceof Error ? error : new Error(String(error));
      }
      if (share) {
        // The dumps this run leaves here: the ones present, and this one under its dated name.
        const local = new Set([
          ...readdirSync(backupDir).filter((name) => DUMP_NAME.test(name)),
          basename(file),
        ]);
        const trip = guardTrip(memos, share, local.size, dest);
        if (trip) throw new Error(trip);
      }
    }
    // Transcripts: owner only.
    chmodSync(partial, 0o600);
    renameSync(partial, file);
  } finally {
    rmSync(partial, { force: true });
  }
  // Named, but the share could not be checked: no prune and no mirror, so nothing reaches it blind.
  if (listError) throw listError;
  const { kept, removed } = prune(backupDir);
  mirror(backupDir, dest);
  return { file, memos, kept, removed };
}

if (import.meta.main) {
  const dest = process.env["IRIS_BACKUP_DEST"] || DEFAULT_DEST;
  try {
    const result = runBackup({
      dataDir: process.env["IRIS_DATA"] || join(homedir(), ".iris", "data"),
      backupDir: join(homedir(), ".iris", "backups"),
      dest,
      now: new Date(),
      accept: process.env["IRIS_BACKUP_ACCEPT"] === "1",
    });
    const { file, memos, kept, removed } = result;
    process.stdout.write(
      `db-backup: ${file} (${memos} memos, ${statSync(file).size} bytes), ${kept} kept, ${removed} removed, mirrored to ${dest}\n`,
    );
  } catch (error) {
    process.stderr.write(`db-backup failed: ${message(error)}\n`);
    process.exit(1);
  }
}
