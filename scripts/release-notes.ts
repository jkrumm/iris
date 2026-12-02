// The notes step of a Mac release: what changed for the user since the previous release, from changie fragments, never from commit subjects.
//
//   bun scripts/release-notes.ts [--head <rev>] [--since <rev>] [--version <v>] [--html <file>] [--name <file>]   prints the notes (markdown)
//   bun scripts/release-notes.ts prune [--since <rev>]                       deletes (git rm) the fragments and the lead the latest release carried
//   bun scripts/release-notes.ts appcast <appcast.xml> <version> <name>      the appcast item's title becomes the release name when a lead names it
//
// The fragments of a release are those the head has under .changes/unreleased/ and the previous published Mac release's commit does not.
// The lead (.changes/unreleased/lead.md) is the release's when the head's differs from that commit's: its `# <title>` line names the release
// (`v<version> — <title>`, and the version heading after the date), the rest of it heads the notes.
// Nothing is consumed and nothing is committed back: a release runs unattended, and a [skip ci] commit on master would have no `check` run,
// which the deploy poller refuses. --since defaults to that release's target (asked from GitHub), --version to scripts/version.ts.
// Needs the pinned changie (`bun install --frozen-lockfile` at the repo root).
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { computeVersion } from "./version";

const UNRELEASED = ".changes/unreleased";
const LEAD = `${UNRELEASED}/lead.md`;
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

type Lead = { title?: string | undefined; text: string };

/** The lead's `# <title>` line and the text under it; either may be missing. */
export function parseLead(lead: string): Lead {
  const trimmed = lead.trim();
  const titled = /^# (.+)\n?/.exec(trimmed);
  return {
    title: titled?.[1]?.trim() || undefined,
    text: (titled ? trimmed.slice(titled[0].length) : trimmed).trim(),
  };
}

/** The GitHub release name and the appcast item title: `v<version>`, with the lead's title after a dash. */
export function releaseName(version: string, title?: string): string {
  return title ? `v${version} — ${title}` : `v${version}`;
}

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

/** The blob of one file at a revision; undefined when the revision has no such file. */
function blobAt(repo: string, rev: string, path: string): string | undefined {
  const line = run("git", ["-C", repo, "ls-tree", rev, "--", path]).trim();
  return line ? line.split(/\s+/)[2] : undefined;
}

/** The lead of a release: the lead file at head, unless the previous release's commit holds the very same file. */
function leadOf(repo: string, head: string, since: string | undefined): Lead | undefined {
  const now = blobAt(repo, head, LEAD);
  if (now === undefined || now === (since ? blobAt(repo, since, LEAD) : undefined))
    return undefined;
  return parseLead(run("git", ["-C", repo, "show", `${head}:${LEAD}`]));
}

/** The title after the day on the version heading, the first line changie prints. */
function withTitle(notes: string, title: string | undefined): string {
  if (!title) return notes;
  const [heading = "", ...rest] = notes.split("\n");
  return [`${heading.trimEnd()} — ${title}`, ...rest].join("\n");
}

type ReleaseArgs = {
  repo: string;
  head?: string | undefined;
  since?: string | undefined;
  version: string;
  changie?: string | undefined;
};

/** One release: its markdown, as changie renders its fragments, and its name. Read from the commits, never the working tree. */
export function releaseOf({
  repo,
  head = "HEAD",
  since,
  version,
  changie = CHANGIE,
}: ReleaseArgs): { markdown: string; name: string } {
  const shipped = new Set(since ? fragmentsAt(repo, since) : []);
  const fragments = fragmentsAt(repo, head).filter((path) => !shipped.has(path));
  const lead = leadOf(repo, head, since);
  if (fragments.length === 0 && !lead?.title && !lead?.text)
    return { markdown: `${EMPTY}\n`, name: releaseName(version) };
  if (!existsSync(changie))
    throw new Error(`no changie at ${changie}: run bun install --frozen-lockfile at the repo root`);
  // changie batches every fragment of its directory, so it runs on a scratch copy that holds only this release's.
  const dir = mkdtempSync(join(tmpdir(), "iris-notes-"));
  try {
    mkdirSync(join(dir, UNRELEASED), { recursive: true });
    for (const path of [".changie.yaml", ...fragments])
      writeFileSync(join(dir, path), run("git", ["-C", repo, "show", `${head}:${path}`]));
    // changie resolves --header-path inside the unreleased directory; the title line is not part of the text.
    if (lead?.text) writeFileSync(join(dir, UNRELEASED, "lead.md"), `${lead.text}\n`);
    const header = lead?.text ? ["--header-path", "lead.md"] : [];
    const notes = run(
      process.execPath,
      [changie, "batch", version, "--dry-run", ...header],
      dir,
    ).trim();
    return {
      markdown: `${withTitle(notes, lead?.title)}\n`,
      name: releaseName(version, lead?.title),
    };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

/** The markdown of one release, as changie renders its fragments (see releaseOf). */
export function releaseNotes(args: ReleaseArgs): string {
  return releaseOf(args).markdown;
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

/** Deletes the fragments, and the lead, that a published release already carried. Selection never needs it; it keeps the directory short. */
export function prune({ repo, since }: { repo: string; since: string }): string[] {
  const here = new Set(fragmentsAt(repo, "HEAD"));
  const done = fragmentsAt(repo, since).filter((path) => here.has(path));
  const lead = blobAt(repo, "HEAD", LEAD);
  if (lead !== undefined && lead === blobAt(repo, since, LEAD)) done.push(LEAD);
  if (done.length > 0) run("git", ["-C", repo, "rm", "--quiet", "--", ...done]);
  return done;
}

const escapeXml = (s: string) =>
  s
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");

/** generate_appcast titles the item with the bare version; a lead's title makes the item title the release name. */
export function appcastTitle(xml: string, version: string, name: string): string {
  if (name === releaseName(version)) return xml;
  const bare = `<title>${version}</title>`;
  if (xml.split(bare).length !== 2) throw new Error(`the appcast needs one item titled ${version}`);
  return xml.replace(bare, () => `<title>${escapeXml(name)}</title>`);
}

function main(argv: string[]) {
  const opt = (name: string) => {
    const i = argv.indexOf(`--${name}`);
    return i === -1 ? undefined : argv[i + 1];
  };
  if (argv[0] === "appcast") {
    const [, file = "", appVersion = "", name = ""] = argv;
    if (!file || !appVersion || !name)
      throw new Error("usage: appcast <appcast.xml> <version> <name>");
    writeFileSync(file, appcastTitle(readFileSync(file, "utf8"), appVersion, name));
    return;
  }
  const repo = opt("repo") ?? process.cwd();
  const since = opt("since") ?? previousReleaseCommit(process.env["RELEASE_REPO"] || "jkrumm/iris");
  if (argv[0] === "prune") {
    for (const path of since ? prune({ repo, since }) : []) console.log(`  pruned ${path}`);
    return;
  }
  const head = opt("head") ?? "HEAD";
  const version = opt("version") ?? computeVersion({ repo, head });
  const { markdown, name } = releaseOf({ repo, head, since, version });
  const html = opt("html");
  if (html) writeFileSync(html, notesHtml(markdown));
  const nameFile = opt("name");
  if (nameFile) writeFileSync(nameFile, name);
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
