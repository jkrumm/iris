import { afterEach, beforeEach, describe, expect, it } from "bun:test";
import { copyFile, mkdir, mkdtemp, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import {
  appcastTitle,
  currentRelease,
  historyOf,
  notesHtml,
  notesText,
  parseNotes,
  previousReleaseCommit,
  prune,
  publishedReleases,
  releaseNotes,
  releaseOf,
  sparkleHtml,
  type PublishedRelease,
} from "./release-notes";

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

const lead = (text: string) => writeFile(join(repo, ".changes/unreleased/lead.md"), text);

describe("lead title", () => {
  it("moves a titled lead's title onto the version heading and names the release by it", async () => {
    await fragment("Fixed-1", "Fixed", "A fix.");
    await lead("# Deploys wait\n\nThe lead text.\n");
    commit("feat(apple): new");
    const { markdown, name } = releaseOf({ repo, version: "0.2.0" });
    expect(markdown.split("\n")[0]).toMatch(/^## 0\.2\.0 - \d{4}-\d\d-\d\d — Deploys wait$/);
    expect(markdown.split("\n")[1]).toBe("The lead text.");
    expect(markdown).not.toContain("# Deploys wait");
    expect(name).toBe("v0.2.0 — Deploys wait");
  });

  it("keeps the bare heading for an untitled lead, and names the release by its version", async () => {
    await fragment("Fixed-1", "Fixed", "A fix.");
    await lead("The lead text.\n");
    commit("feat(apple): new");
    const { markdown, name } = releaseOf({ repo, version: "0.2.0" });
    expect(markdown.split("\n")[0]).toMatch(/^## 0\.2\.0 - \d{4}-\d\d-\d\d$/);
    expect(markdown.split("\n")[1]).toBe("The lead text.");
    expect(name).toBe("v0.2.0");
  });

  it("keeps the bare heading and the bare name for a release without a lead", async () => {
    await fragment("Fixed-1", "Fixed", "A fix.");
    commit("feat(apple): new");
    const { markdown, name } = releaseOf({ repo, version: "0.2.0" });
    expect(markdown.split("\n")[0]).toMatch(/^## 0\.2\.0 - \d{4}-\d\d-\d\d$/);
    expect(name).toBe("v0.2.0");
  });

  it("does not take the lead the previous release carried", async () => {
    await fragment("Fixed-1", "Fixed", "A fix.");
    await lead("# Old\n\nOld text.\n");
    const since = commit("feat(apple): old");
    await fragment("Fixed-2", "Fixed", "Another fix.");
    commit("fix: b");
    const { markdown, name } = releaseOf({ repo, since, version: "0.2.1" });
    expect(markdown).not.toContain("Old text.");
    expect(markdown.split("\n")[0]).toMatch(/^## 0\.2\.1 - \d{4}-\d\d-\d\d$/);
    expect(name).toBe("v0.2.1");
  });

  it("takes a lead written after the previous release", async () => {
    await fragment("Fixed-1", "Fixed", "A fix.");
    await lead("# Old\n\nOld text.\n");
    const since = commit("feat(apple): old");
    await lead("# New\n\nNew text.\n");
    await fragment("Fixed-2", "Fixed", "Another fix.");
    commit("feat(apple): new");
    const { name } = releaseOf({ repo, since, version: "0.3.0" });
    expect(name).toBe("v0.3.0 — New");
  });
});

describe("a lead without fragments", () => {
  it("still titles the release, with its text under the heading", async () => {
    await lead("# Deploys wait\n\nThe lead text.\n");
    commit("docs: lead only");
    const { markdown, name } = releaseOf({ repo, version: "0.2.0" });
    expect(markdown.split("\n")[0]).toMatch(/^## 0\.2\.0 - \d{4}-\d\d-\d\d — Deploys wait$/);
    expect(markdown).toContain("The lead text.");
    expect(name).toBe("v0.2.0 — Deploys wait");
  });
});

describe("prune with a lead", () => {
  it("removes the lead the release carried, and not one written after it", async () => {
    await fragment("Fixed-1", "Fixed", "Shipped.");
    await lead("# Shipped\n\nText.\n");
    const since = commit("feat(apple): a");
    await lead("# Next\n\nNext text.\n");
    commit("docs: next lead");
    expect(prune({ repo, since })).toEqual([".changes/unreleased/Fixed-1.yaml"]);
    expect(await readdir(join(repo, ".changes/unreleased"))).toEqual(["lead.md"]);
  });

  it("removes a carried lead with its fragments", async () => {
    await fragment("Fixed-1", "Fixed", "Shipped.");
    await lead("# Shipped\n\nText.\n");
    const since = commit("feat(apple): a");
    commit("chore: nothing");
    expect(prune({ repo, since })).toEqual([
      ".changes/unreleased/Fixed-1.yaml",
      ".changes/unreleased/lead.md",
    ]);
  });
});

const body = (version: string, day: string, kinds: Record<string, string[]>, title?: string) =>
  [
    `## ${version} - ${day}${title ? ` — ${title}` : ""}`,
    ...Object.entries(kinds).flatMap(([kind, items]) => [
      "",
      `### ${kind}`,
      "",
      ...items.map((i) => `* ${i}`),
    ]),
    "",
  ].join("\n");

const api = (releases: { tag: string; name?: string; date?: string; body: string }[]) => () =>
  JSON.stringify(releases.map((r) => ({ name: null, date: "2026-12-01T10:00:00Z", ...r })));

describe("publishedReleases", () => {
  it("reads notes, titles and builds, and leaves out maintenance and commit-subject bodies", () => {
    const releases = publishedReleases(
      "o/r",
      api([
        { tag: "mac-v0.24.12-1051", name: "v0.24.12", body: "Maintenance release.\n" },
        {
          tag: "mac-v0.24.11-1043",
          name: "v0.24.11 — Quiet nights",
          date: "2026-12-15T21:10:12Z",
          body: body(
            "0.24.11",
            "2026-12-15",
            { Added: ["A."], Fixed: ["B.", "C."] },
            "Quiet nights",
          ),
        },
        {
          tag: "mac-v0.21.1-934",
          name: "Iris Mac 0.21.1 (934)",
          body: "- fix(apple): visual sweep\n- feat(ui): tooltip\n",
        },
        { tag: "ios-v1-2", body: "x" },
      ]),
    );
    expect(releases).toEqual([
      { version: "0.24.12", build: "1051", date: "2026-12-01", groups: [] },
      {
        version: "0.24.11",
        build: "1043",
        date: "2026-12-15",
        title: "Quiet nights",
        groups: [
          { kind: "Added", items: ["A."] },
          { kind: "Fixed", items: ["B.", "C."] },
        ],
      },
      { version: "0.21.1", build: "934", date: "2026-12-01", groups: [] },
    ]);
    expect(historyOf({ published: releases }).map((r) => r.version)).toEqual(["0.24.11"]);
  });

  it("throws when GitHub cannot be asked", () => {
    expect(() =>
      publishedReleases("o/r", () => {
        throw new Error("gh api: timeout");
      }),
    ).toThrow(/timeout/);
  });
});

describe("historyOf", () => {
  const published: PublishedRelease[] = [
    { version: "0.2.1", build: "21", date: "2026-12-02", groups: [] },
    {
      version: "0.2.0",
      build: "20",
      date: "2026-12-01",
      groups: [{ kind: "Added", items: ["Two."] }],
    },
    {
      version: "0.2.0",
      build: "19",
      date: "2026-11-30",
      groups: [{ kind: "Added", items: ["Old two."] }],
    },
    {
      version: "0.1.0",
      build: "10",
      date: "2026-11-01",
      groups: [{ kind: "Fixed", items: ["One."] }],
    },
  ];

  it("puts this release first, then the earlier ones with notes, one per version", () => {
    const current = currentRelease(
      body("0.3.0", "2026-12-03", { Changed: ["Three."] }, "Third"),
      "0.3.0",
      "v0.3.0 — Third",
    );
    expect(historyOf({ current, published }).map((r) => [r.version, r.title])).toEqual([
      ["0.3.0", "Third"],
      ["0.2.0", undefined],
      ["0.1.0", undefined],
    ]);
  });

  it("is only the earlier releases when this one is a maintenance release, and does not repeat a rebuilt version", () => {
    expect(currentRelease("Maintenance release.\n", "0.2.2", "v0.2.2")).toBeUndefined();
    const current = currentRelease(
      body("0.2.0", "2026-12-03", { Fixed: ["Again."] }),
      "0.2.0",
      "v0.2.0",
    );
    const versions = historyOf({ current, published }).map((r) => r.version);
    expect(versions).toEqual(["0.2.0", "0.1.0"]);
    expect(historyOf({ published: [] })).toEqual([]);
  });
});

describe("parseNotes and notesText", () => {
  const md = body("0.3.0", "2026-12-03", { Added: ["A."], Fixed: ["B."] }, "Third");

  it("reads the heading and the groups", () => {
    expect(parseNotes(md)).toEqual({
      version: "0.3.0",
      date: "2026-12-03",
      title: "Third",
      groups: [
        { kind: "Added", items: ["A."] },
        { kind: "Fixed", items: ["B."] },
      ],
    });
    expect(parseNotes("Maintenance release.\n").groups).toEqual([]);
  });

  it("is plain text for What to Test, capped at 4000 characters", () => {
    expect(notesText(md)).toBe("Third\n\nAdded\n• A.\n\nFixed\n• B.\n");
    expect(notesText("Maintenance release.\n")).toBe("Maintenance release.\n");
    const long = body("0.3.0", "2026-12-03", { Added: ["x".repeat(5000)] });
    expect(notesText(long).length).toBeLessThanOrEqual(4001);
  });
});

describe("sparkleHtml", () => {
  const group = (item: string) => [{ kind: "Added", items: [item] }];
  const published: PublishedRelease[] = [
    { version: "0.2.1", build: "21", date: "2026-12-02", groups: [] },
    { version: "0.2.0", build: "20", date: "2026-12-01", groups: group("Two.") },
    { version: "0.1.0", build: "10", date: "2026-11-01", groups: group("One.") },
  ];

  it("holds this release and the earlier ones, each keyed by its build, with a marker for a release without notes", () => {
    const html = sparkleHtml({
      build: "22",
      markdown: body("0.3.0", "2026-12-03", { Added: ["Three."] }),
      published,
    });
    expect(html).toContain("section.sparkle-installed-version ~ section { display: none; }");
    const keys = [...html.matchAll(/data-sparkle-version="(\d+)"/g)].map((m) => m[1]);
    expect(keys).toEqual(["22", "21", "20", "10"]);
    expect(html).toContain('<section data-sparkle-version="21"></section>');
    expect(html).toContain("<li>Two.</li>");
    expect(html.indexOf("Three.")).toBeLessThan(html.indexOf("Two."));
  });

  it("drops the markers older than the oldest page with notes", () => {
    const html = sparkleHtml({
      build: "22",
      markdown: body("0.3.0", "2026-12-03", { Added: ["Three."] }),
      published: [
        { version: "0.2.0", build: "20", date: "2026-12-01", groups: group("Two.") },
        { version: "0.1.2", build: "12", date: "2026-11-02", groups: [] },
        { version: "0.1.1", build: "11", date: "2026-11-01", groups: [] },
      ],
    });
    expect([...html.matchAll(/data-sparkle-version="(\d+)"/g)].map((m) => m[1])).toEqual([
      "22",
      "20",
    ]);
  });

  it("keeps a maintenance release's line and stops after ten releases with notes", () => {
    const many: PublishedRelease[] = Array.from({ length: 14 }, (_, i) => ({
      version: `0.1.${i}`,
      build: String(100 - i),
      date: "2026-11-01",
      groups: group(`Item ${i}.`),
    }));
    const html = sparkleHtml({ build: "200", markdown: "Maintenance release.\n", published: many });
    expect(html).toContain("<p>Maintenance release.</p>");
    expect(html.match(/<li>/g)).toHaveLength(10);
    expect(html).toContain("Item 9.");
    expect(html).not.toContain("Item 10.");
  });
});

describe("appcastTitle", () => {
  const xml = "<item>\n<title>0.2.0</title>\n</item>";

  it("keeps the bare version without a lead title", () => {
    expect(appcastTitle(xml, "0.2.0", "v0.2.0")).toBe(xml);
  });

  it("titles the item with the release name, escaped", () => {
    expect(appcastTitle(xml, "0.2.0", "v0.2.0 — A & <b>")).toBe(
      "<item>\n<title>v0.2.0 — A &amp; &lt;b&gt;</title>\n</item>",
    );
  });

  it("refuses an appcast without the item title of that version", () => {
    expect(() => appcastTitle("<rss/>", "0.2.0", "v0.2.0 — X")).toThrow(/item titled 0\.2\.0/);
  });
});
