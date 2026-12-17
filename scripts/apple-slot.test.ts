import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import {
  chmodSync,
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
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
  writeFileSync(join(repo, "a.swift"), "let a = 1\n");
  // A stand-in for `factory slot run --name <n> -- <cmd>`: runs <cmd> (rc 75 is the real one's "no slot in time").
  mkdirSync(join(dir, "bin"));
  writeFileSync(
    join(dir, "bin", "factory"),
    '#!/usr/bin/env bash\nwhile [ "$1" != "--" ]; do shift; done; shift\nexec "$@"\n',
    {
      mode: 0o755,
    },
  );
  const git = (...args: string[]) =>
    Bun.spawn(["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.com", ...args], {
      stdout: "ignore",
      stderr: "ignore",
    }).exited;
  await git("init", "-q");
  await git("add", "-A");
  await git("commit", "-q", "-m", "init");
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

/** Runs `apple-slot bash -c <body>`; the body appends to `runs` so a skipped run shows. */
async function run(rc: number, env: Record<string, string> = {}, tag = "run") {
  const body = `echo ${tag} >> "${dir}/runs"; echo boom; exit $RC`;
  const proc = Bun.spawn(["bash", join(repo, "scripts", "apple-slot"), "bash", "-c", body], {
    env: {
      ...Bun.env,
      PATH: `${join(dir, "bin")}:${Bun.env["PATH"]}`,
      CI: "",
      IRIS_APPLE_SLOT: "",
      APPLE_LOCK: join(dir, "lock"),
      IRIS_APPLE_MEMO: join(dir, "memo"),
      FACTORY_ROLE: "lead",
      RC: String(rc),
      ...env,
    } as Record<string, string>,
    stdout: "pipe",
    stderr: "pipe",
  });
  const code = await proc.exited;
  const out = (await new Response(proc.stdout).text()) + (await new Response(proc.stderr).text());
  let runs = 0;
  try {
    runs = readFileSync(join(dir, "runs"), "utf8").trim().split("\n").length;
  } catch {}
  return { code, runs, out };
}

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
