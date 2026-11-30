import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import { copyFile, mkdir, mkdtemp, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { notesHtml, previousReleaseCommit, prune, releaseNotes } from "./release-notes";

let repo: string;

function git(...args: string[]) {
  const r = Bun.spawnSync(["git", "-C", repo, ...args], {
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

function commit(subject: string) {
  git("add", "-A");
  git("commit", "-q", "--allow-empty", "-m", subject);
  return git("rev-parse", "HEAD");
}

const fragment = (name: string, kind: string, body: string) =>
  writeFile(
    join(repo, ".changes/unreleased", `${name}.yaml`),
    `kind: ${kind}\nbody: ${JSON.stringify(body)}\ntime: 2026-01-01T00:00:00Z\n`,
  );

beforeEach(async () => {
  repo = await mkdtemp(join(tmpdir(), "iris-release-notes-"));
  git("init", "-q", "-b", "master");
  await mkdir(join(repo, ".changes/unreleased"), { recursive: true });
  await copyFile(resolve(import.meta.dir, "../.changie.yaml"), join(repo, ".changie.yaml"));
});
afterEach(() => rm(repo, { recursive: true, force: true }));

describe("releaseNotes", () => {
  it("holds the sentences added since the previous release, not older ones or commit subjects", async () => {
    await fragment("Fixed-1", "Fixed", "An old fix.");
    const since = commit("fix(apple): old subject");
    await fragment("Fixed-2", "Fixed", "A new fix.");
    await fragment("Added-1", "Added", "A new thing.");
    commit("feat(apple): new subject");
    const notes = releaseNotes({ repo, since, version: "0.2.0" });
    expect(notes).toMatch(
      /^## 0\.2\.0 - \d{4}-\d\d-\d\d\n+### Added\n+\* A new thing\.\n+### Fixed\n+\* A new fix\.\n$/,
    );
    expect(await readdir(join(repo, ".changes/unreleased"))).toHaveLength(3);
  });

  it("takes every fragment when there is no release yet, and reads the head, not the working tree", async () => {
    await fragment("Fixed-1", "Fixed", "Committed.");
    commit("fix: a");
    await fragment("Fixed-2", "Fixed", "Not committed.");
    const notes = releaseNotes({ repo, version: "0.1.0" });
    expect(notes).toContain("* Committed.");
    expect(notes).not.toContain("Not committed.");
  });

  it("is the maintenance line when the release has no fragment", async () => {
    await fragment("Fixed-1", "Fixed", "Shipped.");
    const since = commit("fix: a");
    commit("fix(apple): no fragment");
    expect(releaseNotes({ repo, since, version: "0.1.1" })).toBe("Maintenance release.\n");
  });

  it("fails on a previous release this clone does not have", () => {
    commit("chore: start");
    expect(() => releaseNotes({ repo, since: "0".repeat(40), version: "0.1.0" })).toThrow(
      /ls-tree/,
    );
  });
});

describe("prune", () => {
  it("removes only the fragments the release carried", async () => {
    await fragment("Fixed-1", "Fixed", "Shipped.");
    const since = commit("fix: a");
    await fragment("Fixed-2", "Fixed", "Pending.");
    commit("fix: b");
    expect(prune({ repo, since })).toEqual([".changes/unreleased/Fixed-1.yaml"]);
    commit("chore: prune");
    expect(releaseNotes({ repo, since, version: "0.1.1" })).toContain("* Pending.");
    expect(await readdir(join(repo, ".changes/unreleased"))).toEqual(["Fixed-2.yaml"]);
  });
});

describe("previousReleaseCommit", () => {
  it("is the target of the newest published Mac release", () => {
    const answers = ["mac-v0.2.0-9\n", "abc123\n"];
    expect(previousReleaseCommit("o/r", () => answers.shift() ?? "")).toBe("abc123");
  });

  it("is undefined with no release, and throws when the lookup fails", () => {
    expect(previousReleaseCommit("o/r", () => "")).toBeUndefined();
    expect(() =>
      previousReleaseCommit("o/r", () => {
        throw new Error("gh: timeout");
      }),
    ).toThrow(/timeout/);
  });
});

describe("notesHtml", () => {
  it("renders headings and bullets and escapes the text", () => {
    expect(notesHtml("## 1.0.0 - x\n\n### Fixed\n* A <b> & `code`.\n* Two.\n")).toBe(
      "<h2>1.0.0 - x</h2>\n<h3>Fixed</h3>\n<ul><li>A &lt;b&gt; &amp; <code>code</code>.</li><li>Two.</li></ul>\n",
    );
    expect(notesHtml("Maintenance release.\n")).toBe("<p>Maintenance release.</p>\n");
  });
});
