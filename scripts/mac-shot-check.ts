#!/usr/bin/env bun
// mac-shot-check.ts — the live shots against a built Mac app on fakes (hosted CI, `make check-apple`): the app is launched with the
// default on, `iris://debug/shot` is opened, and the pictures it writes are read back.
//
//   bun scripts/mac-shot-check.ts <IrisMac.app>
//
// Exit 0 when the run wrote its manifest, nothing is missing, the main window's sidebar entries and the viewer are pictured and no
// picture is of one colour. The app quits itself after the run (`-IrisMacShotQuit`).
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join, resolve } from "node:path";
import { isSingleColor } from "./proof-pictures";

/** The sidebar entries every Mac window has, and the viewer the sample pins give. */
export const EXPECTED = ["main-agents", "main-chats", "main-favorites", "main-archive", "viewer"];

interface Manifest {
  version: string;
  build: string;
  pictures: { file: string; window: string; appearance: string; source: string }[];
  missing: string[];
}

/** The failures of one run folder, one line each, empty when it is good. */
export function checkShots(folder: string, expected: string[] = EXPECTED): string[] {
  const manifest = JSON.parse(readFileSync(join(folder, "manifest.json"), "utf8")) as Manifest;
  const failures = manifest.missing.map((line) => `missing: ${line}`);
  const files = manifest.pictures.map((picture) => picture.file);
  // A fresh fake launch shows no window: one that is open before the sweep was opened by the URL itself.
  for (const picture of manifest.pictures)
    if (picture.file.startsWith("open-"))
      failures.push(`${picture.file}: a window opened by itself (${picture.window})`);
  for (const name of expected)
    if (!files.includes(`${name}.png`)) failures.push(`${name}.png: not in the manifest`);
  for (const file of files) {
    const path = join(folder, file);
    if (!existsSync(path)) failures.push(`${file}: named in the manifest, not written`);
    else if (isSingleColor(readFileSync(path)))
      failures.push(`${file}: one colour, nothing was drawn`);
  }
  return failures;
}

function folders(root: string): string[] {
  return existsSync(root) ? readdirSync(root) : [];
}

async function main(app: string): Promise<number> {
  const shots = join(homedir(), "Library/Caches/com.jkrumm.iris.mac/shots");
  if (Bun.spawnSync(["pgrep", "-x", "IrisMac"]).exitCode === 0) {
    console.error("an IrisMac is already running; quit it first");
    return 1;
  }
  const before = new Set(folders(shots));
  const open = (args: string[]) => Bun.spawnSync(["open", "-g", "-a", app, ...args]);
  const launch = open([
    "--args",
    "-IrisFakeData",
    "-IrisDebugShots",
    "YES",
    "-IrisMacSampleAgents",
    "-IrisMacShotQuit",
    // No window restored from an earlier launch.
    "-ApplePersistenceIgnoreState",
    "YES",
  ]);
  if (launch.exitCode !== 0) {
    console.error(`the app did not launch: ${launch.stderr.toString()}`);
    return 1;
  }
  await Bun.sleep(5000);
  const url = open(["iris://debug/shot"]);
  if (url.exitCode !== 0) {
    console.error(`the URL did not open: ${url.stderr.toString()}`);
    return 1;
  }
  for (let second = 0; second < 180; second++) {
    await Bun.sleep(1000);
    const folder = folders(shots).find(
      (name) => !before.has(name) && existsSync(join(shots, name, "manifest.json")),
    );
    if (!folder) continue;
    const path = join(shots, folder);
    const failures = checkShots(path);
    for (const failure of failures) console.log(`FAIL: ${failure}`);
    console.log(readFileSync(join(path, "manifest.json"), "utf8"));
    console.log(`pictures: ${path}`);
    return failures.length === 0 ? 0 : 1;
  }
  console.error("no manifest within 180 s of opening iris://debug/shot");
  return 1;
}

if (import.meta.main) {
  const app = process.argv[2];
  if (!app || !existsSync(app)) {
    console.error("usage: bun scripts/mac-shot-check.ts <IrisMac.app>");
    process.exit(2);
  }
  process.exit(await main(resolve(app)));
}
