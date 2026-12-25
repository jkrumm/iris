import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const source = new URL("./sim-slim", import.meta.url).pathname;

// Stand-ins for the two macOS tools the stamp reads. kern.boottime moves its usec field on every call, as on the mini;
// kern.bootsessionuuid stays fixed for one host boot. The stamp must follow the boot, not the moving clock.
const XCRUN = `
echo "$*" >> "$SIM_TEST_DIR/xcrun.log"
if [ "$1 $2 $3" = "simctl list devices" ]; then
  printf '%s' '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[{"name":"iPhone 17","udid":"TEST-UDID"}]}}'
fi
exit 0
`;
const SYSCTL = `
case "$*" in
  *kern.bootsessionuuid*) cat "$SIM_TEST_DIR/bootid" ;;
  *kern.boottime*)
    n=$(cat "$SIM_TEST_DIR/usec" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$SIM_TEST_DIR/usec"
    echo "{ sec = 1797240267, usec = $((700000 + n)) } Mon Dec 14 10:24:27 2026" ;;
  *) exit 1 ;;
esac
`;

let dir = "";
let bin = "";
let home = "";
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "sim-slim-"));
  bin = join(dir, "bin");
  home = join(dir, "home");
  mkdirSync(bin);
  mkdirSync(home);
  stub("xcrun", XCRUN);
  stub("sysctl", SYSCTL);
  setBoot("BOOT-A");
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

function stub(name: string, body: string) {
  const path = join(bin, name);
  writeFileSync(path, `#!/usr/bin/env bash\n${body}`);
  chmodSync(path, 0o755);
}

function setBoot(id: string) {
  writeFileSync(join(dir, "bootid"), `${id}\n`);
}

/** Runs scripts/sim-slim once against the stand-ins; returns its exit code and output. */
async function runSlim(): Promise<{ code: number; out: string }> {
  const proc = Bun.spawn(["bash", source], {
    env: {
      ...Bun.env,
      PATH: `${bin}:${Bun.env["PATH"]}`,
      HOME: home,
      CI: "1",
      FORCE: "",
      SIM_NAME: "iPhone 17",
      SIM_OS: "27.0",
      SIM_SLIM_WAIT: "1",
      SIM_TEST_DIR: dir,
    } as Record<string, string>,
    stdout: "pipe",
    stderr: "pipe",
  });
  const code = await proc.exited;
  const out = (await new Response(proc.stdout).text()) + (await new Response(proc.stderr).text());
  return { code, out };
}

/** Runs scripts/sim-slim once and expects it to succeed; returns its output. */
async function slim(): Promise<string> {
  const { code, out } = await runSlim();
  expect(code).toBe(0);
  return out;
}

/** How many services the run disabled so far, read from the stand-in xcrun's log. */
function disabled(): number {
  return readFileSync(join(dir, "xcrun.log"), "utf8")
    .split("\n")
    .filter((line) => line.includes("launchctl disable")).length;
}

describe("sim-slim stamp", () => {
  it("does not slim again on a second run in the same host boot, though kern.boottime moved", async () => {
    expect(await slim()).toContain("sim-slim: disabling");
    const before = disabled();
    expect(before).toBeGreaterThan(0);

    expect(await slim()).not.toContain("sim-slim: disabling");
    expect(disabled()).toBe(before);
  });

  it("slims again after a host reboot", async () => {
    await slim();
    setBoot("BOOT-B");
    expect(await slim()).toContain("sim-slim: disabling");
  });

  it("enables the services taken off the list again in a device an older version slimmed", async () => {
    await slim();
    const marker = join(
      home,
      "Library/Developer/CoreSimulator/Devices/TEST-UDID/data/.iris-sim-slim",
    );
    writeFileSync(marker, "v1 BOOT-A\n");
    writeFileSync(join(dir, "xcrun.log"), "");

    expect(await slim()).toMatch(/sim-slim: boot \d+ s, disable \d+ s, shutdown \d+ s/);
    const calls = readFileSync(join(dir, "xcrun.log"), "utf8");
    for (const label of ["com.apple.gamed", "com.apple.sleepd"]) {
      expect(calls).toContain(`launchctl enable system/${label}\n`);
      expect(calls).not.toContain(`launchctl disable system/${label}\n`);
    }
  });

  it("refuses to stamp an empty boot id, so it never slims on a constant stamp", async () => {
    setBoot("");
    const { code, out } = await runSlim();
    expect(code).not.toBe(0);
    expect(out).toContain("kern.bootsessionuuid is empty");
    expect(out).not.toContain("sim-slim: disabling");
  });
});
