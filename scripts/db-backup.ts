#!/usr/bin/env bun
/**
 * Nightly backup of `iris.db`, run by `launchd/com.jkrumm.iris-backup.plist.template` through `jobrun` (`make backup` runs one now).
 * `VACUUM INTO` writes a consistent dump while the server runs (the database is in WAL mode, so a file copy would miss commits),
 * the dump must pass `integrity_check` and hold the same memo count before it takes its dated name, the newest 14 dumps stay in
 * `~/.iris/backups`, and that directory is mirrored to the backups share. Restore: `docs/release-and-ops.md`.
 *
 * Env: `IRIS_DATA` (default `~/.iris/data`), `IRIS_BACKUP_DEST` (an rsync destination). Exit 0 ok, 1 any failed step.
 */
import { Database } from "bun:sqlite";
import { chmodSync, mkdirSync, readdirSync, renameSync, rmSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const KEEP = 14;
const DUMP_NAME = /^iris-\d{4}-\d{2}-\d{2}\.db$/;
const DEFAULT_DEST = "homelab:/mnt/hdd/backups/iris/";
const BUSY_TIMEOUT_MS = 10_000;

export interface BackupOptions {
  dataDir: string;
  backupDir: string;
  dest: string;
  now: Date;
}

export interface BackupResult {
  file: string;
  memos: number;
  kept: number;
  removed: number;
}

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

export function runBackup({ dataDir, backupDir, dest, now }: BackupOptions): BackupResult {
  mkdirSync(backupDir, { recursive: true, mode: 0o700 });
  const file = join(backupDir, `iris-${day(now)}.db`);
  // Dumped beside the final name, so a failed run leaves an earlier dump of the same day as it was.
  const partial = `${file}.partial`;
  // A killed run leaves its unverified copy behind; none of them may reach the share.
  for (const name of readdirSync(backupDir)) {
    if (name.includes(".db.partial")) rmSync(join(backupDir, name));
  }
  let memos: number;
  try {
    const [before, after] = dump(join(dataDir, "iris.db"), partial);
    memos = verifyDump(partial);
    if (memos < Math.min(before, after) || memos > Math.max(before, after)) {
      throw new Error(`the dump holds ${memos} memos, the database ${before} to ${after}`);
    }
    // Transcripts: owner only.
    chmodSync(partial, 0o600);
    renameSync(partial, file);
  } finally {
    rmSync(partial, { force: true });
  }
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
    });
    const { file, memos, kept, removed } = result;
    process.stdout.write(
      `db-backup: ${file} (${memos} memos, ${statSync(file).size} bytes), ${kept} kept, ${removed} removed, mirrored to ${dest}\n`,
    );
  } catch (error) {
    process.stderr.write(
      `db-backup failed: ${error instanceof Error ? error.message : String(error)}\n`,
    );
    process.exit(1);
  }
}
