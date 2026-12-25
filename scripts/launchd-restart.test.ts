import { afterEach, expect, it } from "bun:test";
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const repo = join(import.meta.dir, "..");
let server: ReturnType<typeof Bun.serve> | undefined;
const scratch: string[] = [];

afterEach(() => {
  server?.stop(true);
  server = undefined;
  for (const dir of scratch.splice(0)) rmSync(dir, { recursive: true, force: true });
});

// Overrides a caller's shell or make can hand down: FORCE skips the guard; MAKEFLAGS, MAKEOVERRIDES and MFLAGS carry it in; MAKEFILES makes make read a file that defines it.
const CALLER_OVERRIDES = ["FORCE", "MAKEFLAGS", "MAKEOVERRIDES", "MFLAGS", "MAKEFILES"];

// Runs the real target against a fake /health with a stub launchctl first in PATH, so a restart is recorded, never executed.
async function launchdRestart(inflight: number, callerEnv: Record<string, string> = {}) {
  const stubDir = mkdtempSync(join(tmpdir(), "launchctl-stub-"));
  const home = mkdtempSync(join(tmpdir(), "launchd-home-"));
  scratch.push(stubDir, home);
  const callLog = join(stubDir, "calls.log");
  writeFileSync(join(stubDir, "launchctl"), `#!/bin/sh\necho "$@" >> "${callLog}"\n`);
  chmodSync(join(stubDir, "launchctl"), 0o755);

  server = Bun.serve({
    port: 0,
    hostname: "127.0.0.1",
    fetch: () => Response.json({ status: "ok", degraded: [], inflight }),
  });

  const env: Record<string, string> = { ...(process.env as Record<string, string>), ...callerEnv };
  for (const key of CALLER_OVERRIDES) delete env[key];
  env["HOME"] = home;
  env["PATH"] = `${stubDir}:${process.env["PATH"] ?? ""}`;

  const proc = Bun.spawn(
    ["make", "-C", repo, "launchd-restart", `HEALTH_URL=http://127.0.0.1:${server.port}/health`],
    { env, stdout: "pipe", stderr: "pipe" },
  );
  const [out, err, code] = await Promise.all([
    new Response(proc.stdout).text(),
    new Response(proc.stderr).text(),
    proc.exited,
  ]);
  return {
    out: out + err,
    code,
    restarted: existsSync(callLog) ? readFileSync(callLog, "utf8") : undefined,
  };
}

it("make launchd-restart refuses while /health reports inflight work (a step running or a take in progress)", async () => {
  const { out, code, restarted } = await launchdRestart(2);
  expect(code).not.toBe(0);
  expect(out).toContain("refusing to restart: 2 memo(s) in flight or take(s) in progress");
  expect(restarted).toBeUndefined();
});

it("make launchd-restart refuses with FORCE=1 and MAKEFLAGS set by the caller (the guard is not bypassed by inherited overrides)", async () => {
  const { out, code, restarted } = await launchdRestart(2, {
    FORCE: "1",
    MAKEFLAGS: "-k",
    MAKEOVERRIDES: "FORCE=1",
    MFLAGS: "-k",
  });
  expect(code).not.toBe(0);
  expect(out).toContain("refusing to restart: 2 memo(s) in flight or take(s) in progress");
  expect(restarted).toBeUndefined();
});

it("make launchd-restart kickstarts the agent when /health is idle", async () => {
  const { out, code, restarted } = await launchdRestart(0);
  expect(code).toBe(0);
  expect(out).toContain("restarted");
  expect(restarted).toContain("kickstart -k gui/");
});
