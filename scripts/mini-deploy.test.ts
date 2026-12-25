import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import { chmod, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

const SCRIPT = join(import.meta.dir, "mini-deploy.sh");
const ready = Boolean(Bun.which("zsh") && Bun.which("git") && Bun.which("jq"));

let home: string;
let app: string;

function git(cwd: string, ...args: string[]) {
  const r = Bun.spawnSync(["git", "-C", cwd, ...args], {
    env: {
      ...process.env,
      GIT_AUTHOR_NAME: "t",
      GIT_AUTHOR_EMAIL: "t@example.com",
      GIT_COMMITTER_NAME: "t",
      GIT_COMMITTER_EMAIL: "t@example.com",
    },
  });
  if (r.exitCode !== 0) throw new Error(r.stderr.toString());
  return r.stdout.toString().trim();
}

// Stand-ins in $HOME/.local/bin, which the script puts first on its PATH: nothing here reaches GitHub, the server or launchd.
async function stub(name: string, body: string) {
  const file = join(home, ".local", "bin", name);
  await writeFile(file, `#!/bin/sh\n${body}\n`);
  await chmod(file, 0o755);
}

// One poller tick over a deploy whose diff is exactly `paths`; returns whether it restarted the service, and its log.
async function tick(paths: string[]) {
  const origin = join(home, "origin");
  await mkdir(origin);
  git(origin, "init", "-q", "-b", "master");
  git(origin, "commit", "-q", "--allow-empty", "-m", "base");
  git(home, "clone", "-q", origin, app);
  await writeFile(join(home, ".iris", "deployed-sha"), git(origin, "rev-parse", "HEAD"));
  for (const path of paths) {
    await mkdir(join(origin, path, ".."), { recursive: true });
    await writeFile(join(origin, path), "x\n");
  }
  git(origin, "add", "-A", "-f");
  git(origin, "commit", "-q", "-m", "change");
  await mkdir(join(app, "server"), { recursive: true });
  const r = Bun.spawnSync(["zsh", SCRIPT], { env: { ...process.env, HOME: home, ZDOTDIR: home } });
  const out = r.stdout.toString() + r.stderr.toString();
  expect(await readFile(join(home, ".iris", "deployed-sha"), "utf8")).toBe(
    `${git(origin, "rev-parse", "HEAD")}\n`,
  );
  return { restarted: await Bun.file(join(home, "kicked")).exists(), out };
}

describe.skipIf(!ready)("mini-deploy", () => {
  beforeEach(async () => {
    home = await mkdtemp(join(tmpdir(), "mini-deploy-test-"));
    app = join(home, ".iris", "app");
    await mkdir(join(home, ".iris"), { recursive: true });
    await mkdir(join(home, ".local", "bin"), { recursive: true });
    await stub("secrets-run", "echo token");
    await stub(
      "curl",
      `case "$*" in *check-runs*) echo '{"check_runs":[{"name":"check","status":"completed","conclusion":"success"}]}' ;; *) echo '{"inflight":0}' ;; esac`,
    );
    // `print` answers a new pid once `kickstart` ran.
    await stub(
      "launchctl",
      `case "$1" in kickstart) touch "$HOME/kicked" ;; print) [ -f "$HOME/kicked" ] && echo "pid = 2" || echo "pid = 1" ;; esac`,
    );
    await stub("bun", "exit 0");
  });
  afterEach(() => rm(home, { recursive: true, force: true }));

  const cases: [string, string[], boolean][] = [
    ["release notes only", [".changes/unreleased/Fixed-1.yaml", ".changes/0.22.0.md"], false],
    ["web only", ["web/src/main.ts", "web/package.json", "web/bun.lock"], false],
    [
      "scripts, CI, docs and root files",
      ["scripts/demo.ts", "scripts/release-hooks.sh", ".github/workflows/check.yml", "docs/TDD.md"],
      false,
    ],
    ["server tests and markdown", ["server/src/app.test.ts", "server/AGENTS.md"], false],
    ["server source", ["server/src/app.ts", "server/src/app.test.ts"], true],
    ["the mini's env template", [".env.mini.tpl"], true],
    ["the server lockfile", ["server/bun.lock"], true],
    ["the launcher", ["scripts/launch.sh"], true],
  ];

  it.each(cases)(
    "%s",
    async (_name, paths, restarts) => {
      const { restarted, out } = await tick(paths);
      expect({ restarted, out }).toEqual({ restarted: restarts, out: expect.any(String) });
    },
    30_000,
  );

  // A tick that died between the reset and the marker leaves the clone's HEAD on the commit about to be deployed.
  it.each([
    ["the restart never comes back healthy", "server/src/app.ts"],
    ["bun install fails", "server/bun.lock"],
  ])(
    "rolls back to the deployed commit, not to HEAD, when %s",
    async (_name, path) => {
      const origin = join(home, "origin");
      await mkdir(join(origin, "server", "src"), { recursive: true });
      git(origin, "init", "-q", "-b", "master");
      await writeFile(join(origin, "server", "keep"), "x\n");
      git(origin, "add", "-A");
      git(origin, "commit", "-q", "-m", "base");
      const deployed = git(origin, "rev-parse", "HEAD");
      await writeFile(join(home, ".iris", "deployed-sha"), deployed);
      await writeFile(join(origin, path), "x\n");
      git(origin, "add", "-A", "-f");
      git(origin, "commit", "-q", "-m", "broken");
      git(home, "clone", "-q", origin, app);
      await stub("sleep", "exit 0");
      await stub("bun", "exit 1");
      await stub(
        "curl",
        `case "$*" in *check-runs*) echo '{"check_runs":[{"name":"check","status":"completed","conclusion":"success"}]}' ;; *) [ -f "$HOME/kicked" ] && exit 22; echo '{"inflight":0}' ;; esac`,
      );

      const r = Bun.spawnSync(["zsh", SCRIPT], {
        env: { ...process.env, HOME: home, ZDOTDIR: home },
      });

      expect(r.exitCode).toBe(1);
      expect(git(app, "rev-parse", "HEAD")).toBe(deployed);
      expect(await readFile(join(home, ".iris", "failed-sha"), "utf8")).toBe(
        `${git(origin, "rev-parse", "HEAD")}\n`,
      );
    },
    60_000,
  );

  it("warns about a launchd template without a restart", async () => {
    const { restarted, out } = await tick(["launchd/com.jkrumm.iris.plist.template"]);
    expect(restarted).toBe(false);
    expect(out).toContain("launchd/ templates changed");
  }, 30_000);
});
