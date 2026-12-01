// The notes step of a Mac release: what changed for the user since the previous release, from changie fragments, never from commit subjects.
//
//   bun scripts/release-notes.ts [--head <rev>] [--since <rev>] [--version <v>] [--html <file>]   prints the notes (markdown)
//   bun scripts/release-notes.ts prune [--since <rev>]                       deletes (git rm) the fragments the latest release carried
//
// The fragments of a release are those the head has under .changes/unreleased/ and the previous published Mac release's commit does not.
// Nothing is consumed and nothing is committed back: a release runs unattended, and a [skip ci] commit on master would have no `check` run,
// which the deploy poller refuses. --since defaults to that release's target (asked from GitHub), --version to scripts/version.ts.
// Needs the pinned changie (`bun install --frozen-lockfile` at the repo root).
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { computeVersion } from "./version";

const UNRELEASED = ".changes/unreleased";
const EMPTY = "Maintenance release.";
// The npm package's JS launcher, run with bun: its shebang would need a node on the release job's PATH.
const CHANGIE = resolve(import.meta.dir, "../node_modules/changie/npm/changie.js");

type Run = (command: string, args: string[], cwd?: string) => string;

const run: Run = (command, args, cwd) => {
  const r = spawnSync(command, args, { cwd, encoding: "utf8", maxBuffer: 16 * 1024 * 1024 });
  if (r.status !== 0)
    throw new Error(`${command} ${args.join(" ")}: ${r.stderr?.trim() || r.error?.message}`);
  return r.stdout;
};

/**
 * The commit of the newest published Mac release, undefined when there is none yet. A failed lookup throws: guessing "no release"
 * would show every user all the notes again.
 */
export function previousReleaseCommit(githubRepo: string, exec: Run = run): string | undefined {
  const tag = exec("gh", [
    "release",
    "list",
    "--repo",
    githubRepo,
    "--limit",
    "100",
    "--exclude-drafts",
    "--json",
    "tagName",
    "--jq",
    '[.[] | select(.tagName | startswith("mac-v"))][0].tagName // empty',
  ]).trim();
  if (!tag) return undefined;
  return exec("gh", [
    "api",
    `repos/${githubRepo}/releases/tags/${tag}`,
    "--jq",
    ".target_commitish",
  ]).trim();
}

function fragmentsAt(repo: string, rev: string): string[] {
  return run("git", ["-C", repo, "ls-tree", "--name-only", rev, "--", `${UNRELEASED}/`])
    .split("\n")
    .filter((path) => path.endsWith(".yaml"));
}

/** The markdown of one release, as changie renders its fragments; read from the commits, never the working tree. */
export function releaseNotes({
  repo,
  head = "HEAD",
  since,
  version,
  changie = CHANGIE,
}: {
  repo: string;
  head?: string | undefined;
  since?: string | undefined;
  version: string;
  changie?: string | undefined;
}): string {
  const shipped = new Set(since ? fragmentsAt(repo, since) : []);
  const fragments = fragmentsAt(repo, head).filter((path) => !shipped.has(path));
  if (fragments.length === 0) return `${EMPTY}\n`;
  if (!existsSync(changie))
    throw new Error(`no changie at ${changie}: run bun install --frozen-lockfile at the repo root`);
  // changie batches every fragment of its directory, so it runs on a scratch copy that holds only this release's.
  const dir = mkdtempSync(join(tmpdir(), "iris-notes-"));
  try {
    mkdirSync(join(dir, UNRELEASED), { recursive: true });
    for (const path of [".changie.yaml", ...fragments])
      writeFileSync(join(dir, path), run("git", ["-C", repo, "show", `${head}:${path}`]));
    return `${run(process.execPath, [changie, "batch", version, "--dry-run"], dir).trim()}\n`;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const inline = (s: string) =>
  s
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replace(/`([^`]+)`/g, "<code>$1</code>");

/** The subset changie renders (headings, bullets, paragraphs) as the HTML that Sparkle's update window shows. */
export function notesHtml(markdown: string): string {
  const out: string[] = [];
  let items: string[] = [];
  const flush = () => {
    if (items.length > 0)
      out.push(`<ul>${items.map((i) => `<li>${inline(i)}</li>`).join("")}</ul>`);
    items = [];
  };
  for (const line of markdown.split("\n").map((l) => l.trim())) {
    const heading = /^(#{2,3}) (.*)$/.exec(line);
    if (line.startsWith("* ")) items.push(line.slice(2));
    else if (heading) {
      flush();
      const level = heading[1]?.length;
      out.push(`<h${level}>${inline(heading[2] ?? "")}</h${level}>`);
    } else if (line) {
      flush();
      out.push(`<p>${inline(line)}</p>`);
    }
  }
  flush();
  return `${out.join("\n")}\n`;
}

/** Deletes the fragments that a published release already carried. Selection never needs it; it keeps the directory short. */
export function prune({ repo, since }: { repo: string; since: string }): string[] {
  const here = new Set(fragmentsAt(repo, "HEAD"));
  const done = fragmentsAt(repo, since).filter((path) => here.has(path));
  if (done.length > 0) run("git", ["-C", repo, "rm", "--quiet", "--", ...done]);
  return done;
}

function main(argv: string[]) {
  const opt = (name: string) => {
    const i = argv.indexOf(`--${name}`);
    return i === -1 ? undefined : argv[i + 1];
  };
  const repo = opt("repo") ?? process.cwd();
  const since = opt("since") ?? previousReleaseCommit(process.env["RELEASE_REPO"] || "jkrumm/iris");
  if (argv[0] === "prune") {
    for (const path of since ? prune({ repo, since }) : []) console.log(`  pruned ${path}`);
    return;
  }
  const head = opt("head") ?? "HEAD";
  const version = opt("version") ?? computeVersion({ repo, head });
  const markdown = releaseNotes({ repo, head, since, version });
  const html = opt("html");
  if (html) writeFileSync(html, notesHtml(markdown));
  process.stdout.write(markdown);
}

if (import.meta.main) {
  try {
    main(process.argv.slice(2));
  } catch (error) {
    console.error(`  release-notes: ${error instanceof Error ? error.message : String(error)}`);
    process.exit(1);
  }
}
