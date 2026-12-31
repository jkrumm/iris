import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const script = new URL("./xcb-retry", import.meta.url).pathname;

let dir = "";
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "xcb-retry-"));
  // A retry runs `xcrun simctl shutdown all`: the real one would close the simulators of other jobs on the host.
  mkdirSync(join(dir, "bin"));
  writeFileSync(join(dir, "bin", "xcrun"), `#!/bin/sh\necho "$*" >> "${dir}/xcrun"\n`, {
    mode: 0o755,
  });
});

/** The script's environment: the stubbed `xcrun`, no retry pause and short waits around a stopped run. */
function env(extra: Record<string, string> = {}): Record<string, string> {
  return {
    ...Bun.env,
    PATH: `${join(dir, "bin")}:${Bun.env["PATH"]}`,
    XCB_RETRY_PAUSE: "0",
    XCB_KILL_GRACE: "0.2",
    // GNU tail -f may poll once a second where it cannot use inotify: a shorter pause drops the last lines on Linux.
    XCB_FLUSH_PAUSE: "1.5",
    ...extra,
  } as Record<string, string>;
}

/** What the stubbed `xcrun` was called with: the retries shut the simulators down through it, never through the real one. */
function xcrunCalls(): string[] {
  const log = join(dir, "xcrun");
  return existsSync(log) ? readFileSync(log, "utf8").trim().split("\n") : [];
}
afterEach(() => rmSync(dir, { recursive: true, force: true }));

/** A fake xcodebuild: prints `first` on its first run and `second` on later ones, exiting with `codes`; counts its runs. */
function fake(first: string, firstCode: number, second = "", secondCode = 0): string {
  const body = `#!/usr/bin/env bash
n=$(cat "${dir}/runs" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "${dir}/runs"
if [ "$n" = 1 ]; then printf '%s\\n' "$FIRST"; exit ${firstCode}; fi
printf '%s\\n' "$SECOND"; exit ${secondCode}
`;
  const path = join(dir, "fake");
  writeFileSync(path, body, { mode: 0o755 });
  return path;
}

async function run(first: string, firstCode: number, second = "", secondCode = 0) {
  rmSync(join(dir, "runs"), { force: true });
  const path = fake(first, firstCode, second, secondCode);
  const proc = Bun.spawn(["bash", script, path], {
    env: env({ FIRST: first, SECOND: second }),
    stdout: "pipe",
    stderr: "pipe",
  });
  const code = await proc.exited;
  const runs = Number(readFileSync(join(dir, "runs"), "utf8").trim());
  return { code, runs, out: await new Response(proc.stdout).text() };
}

describe("xcb-retry", () => {
  it("passes a green run through once", async () => {
    const result = await run("ok", 0);
    expect(result).toMatchObject({ code: 0, runs: 1 });
    expect(xcrunCalls()).toEqual([]);
  });

  it("runs once more on a runner signature and returns the second run's exit code", async () => {
    const found =
      "xcodebuild: error: Unable to find a device matching the provided destination specifier:";
    expect(await run(found, 65, "all passed", 0)).toMatchObject({ code: 0, runs: 2 });
    expect(xcrunCalls()).toEqual(["simctl shutdown all"]);
    expect(await run(found, 65, "still no device", 65)).toMatchObject({ code: 65, runs: 2 });
    const boot =
      "encountered an error (Early unexpected exit, operation never finished bootstrapping";
    expect(await run(boot, 65, "ok", 0)).toMatchObject({ code: 0, runs: 2 });
  });

  it("runs once more when a cold package cache lost a clone", async () => {
    const lost =
      "Git command 'git -C /Users/runner/Library/Caches/org.swift.swiftpm/repositories/Sparkle-09d89c53 config --get remote.origin.url' failed: fatal: cannot change to '/Users/runner/Library/Caches/org.swift.swiftpm/repositories/Sparkle-09d89c53': No such file or directory";
    expect(await run(lost, 74, "ok", 0)).toMatchObject({ code: 0, runs: 2 });
  });

  it("runs once more when a UI test only exceeded its time allowance, never when a test also failed", async () => {
    // The line xcodebuild printed on a hosted runner (run 50214551197, DeepLinkUITests); the same log has no `error: -[` line for that test.
    const timedOut =
      "Test Case '-[IrisUITests.DeepLinkUITests testAConversationLinkOpensTheThread]' exceeded execution time allowance of 4 minutes. The test may have hung;";
    expect(await run(timedOut, 65, "ok", 0)).toMatchObject({ code: 0, runs: 2 });
    const launch = `${timedOut}\n/a/B.swift:52: error: -[IrisUITests.AgentsUITests testX] : Failed to get launch progress for <XCUIApplicationImpl>`;
    expect(await run(launch, 65, "ok", 0)).toMatchObject({ code: 0, runs: 2 });
    const failed = `${timedOut}\n/a/B.swift:70: error: -[IrisUITests.CaptureUITests testX] : XCTAssertTrue failed`;
    expect(await run(failed, 65, "ok", 0)).toMatchObject({ code: 65, runs: 1 });
  });

  it("stops a run that prints nothing for the stall limit and runs it once more", async () => {
    const path = join(dir, "hang");
    writeFileSync(
      path,
      `#!/usr/bin/env bash
n=$(cat "${dir}/runs" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "${dir}/runs"
if [ "$n" = 1 ]; then echo started; trap '' TERM; exec sleep 60; fi
echo ok
`,
      { mode: 0o755 },
    );
    const proc = Bun.spawn(["bash", script, path], {
      env: env({ XCB_STALL_SECONDS: "2", XCB_STALL_POLL: "1" }),
      stdout: "pipe",
      stderr: "pipe",
    });
    const code = await proc.exited;
    const out = await new Response(proc.stdout).text();
    const runs = Number(readFileSync(join(dir, "runs"), "utf8").trim());
    expect({ code, runs }).toEqual({ code: 0, runs: 2 });
    expect(out).toContain("no output for 2 seconds");
    expect(out).toContain("xcb-retry: stall report:");
  }, 30000);

  it("stops a run past its total cap and does not retry it", async () => {
    const path = join(dir, "hang");
    writeFileSync(
      path,
      `#!/usr/bin/env bash
n=$(cat "${dir}/runs" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "${dir}/runs"
echo started; echo "Test Case '-[IrisUITests.DeepLinkUITests testA]' exceeded execution time allowance of 4 minutes."; trap '' TERM; exec sleep 60
`,
      { mode: 0o755 },
    );
    const proc = Bun.spawn(["bash", script, path], {
      env: env({ XCB_STALL_SECONDS: "600", XCB_STALL_POLL: "1", XCB_MAX_SECONDS: "2" }),
      stdout: "pipe",
      stderr: "pipe",
    });
    const code = await proc.exited;
    const out = await new Response(proc.stdout).text();
    const runs = Number(readFileSync(join(dir, "runs"), "utf8").trim());
    expect({ runs, capped: code !== 0 }).toEqual({ runs: 1, capped: true });
    expect(out).toContain("ran past 2 seconds");
  }, 30000);

  it("resumes the retry: the tests that passed are skipped, the one that stalled runs again", async () => {
    const path = join(dir, "resume");
    writeFileSync(
      path,
      `#!/usr/bin/env bash
n=$(cat "${dir}/runs" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "${dir}/runs"
if [ "$n" = 1 ]; then
  echo "Test Case '-[IrisUITests.DeepLinkUITests testA]' started."
  echo "Test Case '-[IrisUITests.DeepLinkUITests testA]' passed (28.2 seconds)."
  echo "Test Case '-[IrisUITests.DeepLinkUITests testB]' started."
  echo "Test Case '-[IrisUITests.DeepLinkUITests testB]' passed (38.3 seconds)."
  echo "Test Case '-[IrisUITests.HistoryScopeUITests testC]' started."
  echo "Test Case '-[IrisUITests.HistoryScopeUITests testC]' exceeded execution time allowance of 4 minutes."
  exit 65
fi
echo "$@" > "${dir}/args"
exit 0
`,
      { mode: 0o755 },
    );
    const proc = Bun.spawn(["bash", script, path], {
      env: env({ XCB_STALL_SECONDS: "600", XCB_STALL_POLL: "1" }),
      stdout: "pipe",
      stderr: "pipe",
    });
    expect(await proc.exited).toBe(0);
    const args = readFileSync(join(dir, "args"), "utf8").trim().split(" ");
    expect(args).toEqual([
      "-skip-testing:IrisUITests/DeepLinkUITests/testA",
      "-skip-testing:IrisUITests/DeepLinkUITests/testB",
    ]);
  }, 30000);

  it("reruns whole without XCB_STALL_SECONDS or when every started UI test passed", async () => {
    const rerun = async (extraEnv: Record<string, string>, extra: string) => {
      const path = join(dir, "whole");
      rmSync(join(dir, "runs"), { force: true });
      writeFileSync(
        path,
        `#!/usr/bin/env bash
n=$(cat "${dir}/runs" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "${dir}/runs"
if [ "$n" = 1 ]; then
  echo "Test Case '-[IrisUITests.DeepLinkUITests testA]' started."
  echo "Test Case '-[IrisUITests.DeepLinkUITests testA]' passed (28.2 seconds)."
  ${extra}
  echo "operation never finished bootstrapping"
  exit 65
fi
echo "args:$#" > "${dir}/args"
exit 0
`,
        { mode: 0o755 },
      );
      const proc = Bun.spawn(["bash", script, path], {
        env: env({ XCB_STALL_POLL: "1", ...extraEnv }),
        stdout: "pipe",
        stderr: "pipe",
      });
      expect(await proc.exited).toBe(0);
      return readFileSync(join(dir, "args"), "utf8").trim();
    };
    expect(await rerun({}, "")).toBe("args:0");
    expect(await rerun({ XCB_STALL_SECONDS: "600" }, "")).toBe("args:0");
  }, 30000);

  it("never runs a red test twice", async () => {
    const swiftTesting =
      'a stall\nunable to connect to "com.apple.instruments.deviceservice.lockdown"\n✘ Test "x" recorded an issue at A.swift:1:1: boom';
    expect(await run(swiftTesting, 65, "ok", 0)).toMatchObject({ code: 65, runs: 1 });
    const xctest =
      "/a/B.swift:70: error: -[IrisUITests.CaptureUITests testX] : XCTAssertTrue failed\noperation never finished bootstrapping";
    expect(await run(xctest, 65, "ok", 0)).toMatchObject({ code: 65, runs: 1 });
  });

  it("leaves an unrelated failure alone", async () => {
    expect(await run("error: no such scheme", 65, "ok", 0)).toMatchObject({ code: 65, runs: 1 });
  });
});
