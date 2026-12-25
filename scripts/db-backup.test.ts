import { Database } from "bun:sqlite";
import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import {
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  utimesSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { runBackup, verifyDump } from "./db-backup";

const NOW = new Date(2026, 11, 7, 3, 10);
const NEXT_DAY = new Date(2026, 11, 8, 3, 10);
const DUMP = "iris-2026-12-07.db";

let root: string;
let dataDir: string;
let backupDir: string;
let dest: string;
let live: Database;

const runOn = (now: Date, accept = false) =>
  runBackup({ dataDir, backupDir, dest: `${dest}/`, now, accept });
const run = () => runOn(NOW);

const ids = (path: string) => {
  const db = new Database(path, { readonly: true });
  try {
    return db.query<{ id: string }, []>("SELECT id FROM memos ORDER BY id").all();
  } finally {
    db.close();
  }
};

/** A dump like the job's: a database file with `memos` rows that passes `integrity_check`. */
function writeDump(path: string, memos: number): void {
  const db = new Database(path, { create: true });
  try {
    db.exec("CREATE TABLE memos (id TEXT PRIMARY KEY)");
    for (let i = 0; i < memos; i++) db.query("INSERT INTO memos VALUES (?)").run(`m${i}`);
  } finally {
    db.close();
  }
}

const dumpName = (i: number) => `iris-2026-11-${String(i + 1).padStart(2, "0")}.db`;

/** The share as the job leaves it: `count` real dumps from November 1st, each of `memos` rows. */
function seedShare(count: number, memos = 3): string[] {
  mkdirSync(dest, { recursive: true });
  const names = Array.from({ length: count }, (_, i) => dumpName(i));
  for (const name of names) writeDump(join(dest, name), memos);
  return names;
}

/** Names and bytes of a directory, so a test can show that nothing in it changed. */
const snapshot = (dir: string) =>
  readdirSync(dir)
    .toSorted()
    .map((name) => `${name}:${readFileSync(join(dir, name)).toString("hex")}`);

beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), "iris-backup-"));
  dataDir = join(root, "data");
  backupDir = join(root, "backups");
  dest = join(root, "share");
  mkdirSync(dataDir);
  // Stays open, like the running server: the rows are committed to the WAL and not yet in the main file.
  live = new Database(join(dataDir, "iris.db"), { create: true });
  live.exec("PRAGMA journal_mode = WAL");
  live.exec("PRAGMA wal_autocheckpoint = 0");
  live.exec("CREATE TABLE memos (id TEXT PRIMARY KEY)");
  live.exec("INSERT INTO memos VALUES ('a'), ('b'), ('c')");
});

afterEach(() => {
  live.close();
  rmSync(root, { recursive: true, force: true });
});

describe("db-backup", () => {
  it("restores the same rows from the mirrored dump", () => {
    expect(run()).toMatchObject({ memos: 3, kept: 1, removed: 0 });

    // The documented restore: the dump copied over iris.db in a data directory without WAL files.
    const restored = join(root, "iris.db");
    copyFileSync(join(dest, DUMP), restored);
    expect(verifyDump(restored)).toBe(3);
    expect(ids(restored)).toEqual([{ id: "a" }, { id: "b" }, { id: "c" }]);
    expect(readdirSync(backupDir)).toEqual([DUMP]);
  });

  it("replaces the dump of the same day", () => {
    run();
    live.exec("INSERT INTO memos VALUES ('d')");
    // rsync compares size and whole-second mtime: age the first mirror, as a day between two runs would.
    utimesSync(join(dest, DUMP), NOW, NOW);

    expect(run()).toMatchObject({ memos: 4, kept: 1 });
    expect(verifyDump(join(dest, DUMP))).toBe(4);
  });

  it("keeps the newest 14 dumps, here and on the destination", () => {
    mkdirSync(backupDir);
    const older = Array.from({ length: 16 }, (_, i) => dumpName(i));
    mkdirSync(dest);
    for (const name of older) {
      writeDump(join(backupDir, name), 3);
      writeDump(join(dest, name), 3);
    }

    expect(run()).toMatchObject({ kept: 14, removed: 3 });
    const expected = [...older.slice(3), DUMP];
    expect(readdirSync(backupDir).toSorted()).toEqual(expected);
    expect(readdirSync(dest).toSorted()).toEqual(expected);
  });

  it("removes what a killed run left behind", () => {
    mkdirSync(backupDir);
    writeFileSync(join(backupDir, "iris-2026-12-06.db.partial"), "half a dump");

    run();
    expect(readdirSync(dest)).toEqual([DUMP]);
  });

  it("fails and writes no dump when there is no database", () => {
    dataDir = join(root, "nowhere");

    expect(run).toThrow();
    expect(readdirSync(backupDir)).toEqual([]);
  });

  it("fails when the share cannot be listed, after naming its dump", () => {
    writeFileSync(dest, "a file where the directory should be");

    expect(run).toThrow("listing the share");
    expect(readdirSync(backupDir)).toEqual([DUMP]);
  });

  it("fails when the mirror fails", () => {
    writeFileSync(dest, "a file where the directory should be");

    // Accepted: no listing, so the error is mirror()'s own.
    expect(() => runOn(NOW, true)).toThrow(/^rsync exited/);
  });

  it("trips on an empty database against a share of 14 dumps, on two days, writing nothing", () => {
    live.exec("DELETE FROM memos");
    seedShare(14);
    const before = snapshot(dest);

    expect(run).toThrow("guard tripped");
    expect(snapshot(dest)).toEqual(before);
    expect(() => runOn(NEXT_DAY)).toThrow("guard tripped");
    expect(snapshot(dest)).toEqual(before);
    // Nothing is named: an empty dump here would be the newest one after a restore.
    expect(readdirSync(backupDir)).toEqual([]);
  });

  it("runs green once the database and the share's dumps are restored", () => {
    live.exec("DELETE FROM memos");
    const names = seedShare(14);
    expect(run).toThrow("guard tripped");
    expect(() => runOn(NEXT_DAY)).toThrow("guard tripped");

    // The restore: the database from a good dump, then the share's dumps copied back into an empty directory.
    live.exec("INSERT INTO memos VALUES ('a'), ('b'), ('c')");
    mkdirSync(backupDir, { recursive: true });
    for (const name of names) copyFileSync(join(dest, name), join(backupDir, name));

    expect(run()).toMatchObject({ memos: 3, kept: 14, removed: 1 });
    for (const name of readdirSync(dest)) {
      expect(verifyDump(join(dest, name))).toBeGreaterThan(0);
    }
  });

  it("trips when the new dump holds under half the share's newest dump", () => {
    seedShare(1, 10);
    const before = snapshot(dest);

    expect(run).toThrow(/holds 10.*IRIS_BACKUP_ACCEPT=1 make backup/);
    expect(snapshot(dest)).toEqual(before);
  });

  it("trips when a good database meets a share of 14 dumps and an empty local directory", () => {
    seedShare(14);
    const before = snapshot(dest);

    expect(run).toThrow("guard tripped");
    expect(snapshot(dest)).toEqual(before);
    expect(readdirSync(backupDir)).toEqual([]);
  });

  it("trips when the share's newest dump cannot be read", () => {
    mkdirSync(dest);
    writeFileSync(join(dest, dumpName(0)), "old");

    expect(run).toThrow(/cannot be read.*IRIS_BACKUP_ACCEPT=1 make backup/);
    expect(readdirSync(dest)).toEqual([dumpName(0)]);
  });

  it("offers no accept when dumps are missing here, though the newest cannot be read", () => {
    seedShare(3);
    writeFileSync(join(dest, dumpName(2)), "old");

    expect(run).toThrow(/cannot be read.*1 dumps here, 3 expected.*then make backup$/);
  });

  it("IRIS_BACKUP_ACCEPT mirrors an empty database once", () => {
    live.exec("DELETE FROM memos");
    seedShare(14);

    expect(runOn(NOW, true)).toMatchObject({ memos: 0, kept: 1 });
    expect(verifyDump(join(dest, DUMP))).toBe(0);
  });
});
