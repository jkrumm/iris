import { afterEach, beforeEach, expect, it } from "bun:test";
import { chmod, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

const root = join(import.meta.dir, "..");
const labels = [
  "com.jkrumm.iris",
  "com.jkrumm.iris-deploy",
  "com.jkrumm.iris-testflight-crashes",
  "com.jkrumm.iris-backup",
];
let dir: string;

beforeEach(async () => {
  dir = await mkdtemp(join(tmpdir(), "iris-launchd-test-"));
  await mkdir(join(dir, "bin"));
  await mkdir(join(dir, "templates"));
  await mkdir(join(dir, ".iris"));
  await writeFile(join(dir, ".iris", "launchd-pending"), "pending");
  for (const label of labels) {
    await writeFile(join(dir, "templates", `${label}.plist.template`), "__HOME__");
  }
  const launchctl = join(dir, "bin", "launchctl");
  await writeFile(
    launchctl,
    `#!/bin/sh
echo "$1 $2 $3" >> "$HOME/calls"
if [ "$1" = bootout ]; then exit 1; fi
label=$(basename "$3" .plist)
count=0
[ ! -f "$HOME/$label.count" ] || count=$(cat "$HOME/$label.count")
count=$((count + 1))
echo "$count" > "$HOME/$label.count"
[ "$FAIL_ALWAYS" != 1 ] && [ "$count" -ge 3 ]
`,
  );
  await chmod(launchctl, 0o755);
  const sleep = join(dir, "bin", "sleep");
  await writeFile(sleep, "#!/bin/sh\nexit 0\n");
  await chmod(sleep, 0o755);
});

afterEach(() => rm(dir, { recursive: true, force: true }));

function install(failAlways = false) {
  return Bun.spawnSync(
    ["make", "-C", root, "launchd-install", `LAUNCHD_DIR=${join(dir, "templates")}`],
    {
      env: {
        ...process.env,
        HOME: dir,
        PATH: `${join(dir, "bin")}:${process.env["PATH"]}`,
        FAIL_ALWAYS: failAlways ? "1" : "0",
      },
    },
  );
}

it("retries each bootstrap after bootout and clears the pending marker", async () => {
  const result = install();
  expect(result.exitCode).toBe(0);
  const calls = (await readFile(join(dir, "calls"), "utf8")).trim().split("\n");
  expect(calls).toHaveLength(16);
  for (const [index, label] of labels.entries()) {
    expect(calls[index * 4]).toContain(`bootout gui/`);
    expect(calls[index * 4]).toContain(label);
    expect(
      calls.slice(index * 4 + 1, index * 4 + 4).every((call) => call.includes(`${label}.plist`)),
    ).toBe(true);
  }
  expect(await Bun.file(join(dir, ".iris", "launchd-pending")).exists()).toBe(false);
});

it("fails after bounded retries without clearing the pending marker", async () => {
  const result = install(true);
  expect(result.exitCode).not.toBe(0);
  expect(result.stderr.toString()).toContain(
    "failed to bootstrap com.jkrumm.iris after 70 attempts",
  );
  expect(await Bun.file(join(dir, ".iris", "launchd-pending")).exists()).toBe(true);
  expect((await readFile(join(dir, "calls"), "utf8")).trim().split("\n")).toHaveLength(71);
});
