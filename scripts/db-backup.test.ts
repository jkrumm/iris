import { Database } from "bun:sqlite";
import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import {
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  rmSync,
  utimesSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { runBackup, verifyDump } from "./db-backup";

const NOW = new Date(2026, 11, 7, 3, 10);
const DUMP = "iris-2026-12-07.db";

let root: string;
let dataDir: string;
let backupDir: string;
let dest: string;
let live: Database;

const run = () => runBackup({ dataDir, backupDir, dest: `${dest}/`, now: NOW });

const ids = (path: string) => {
  const db = new Database(path, { readonly: true });
  try {
    return db.query<{ id: string }, []>("SELECT id FROM memos ORDER BY id").all();
  } finally {
    db.close();
  }
};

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
    mkdirSync(dest);
    const older = Array.from(
      { length: 16 },
      (_, i) => `iris-2026-11-${String(i + 1).padStart(2, "0")}.db`,
    );
    for (const name of older) {
      writeFileSync(join(backupDir, name), "old");
      writeFileSync(join(dest, name), "old");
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

  it("fails when the destination cannot be written", () => {
    writeFileSync(dest, "a file where the directory should be");

    expect(run).toThrow("rsync exited");
  });
});
