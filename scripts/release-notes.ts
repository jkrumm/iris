// The notes step of a Mac release: what changed for the user since the previous release, from changie fragments, never from commit subjects.
//
//   bun scripts/release-notes.ts [--head <rev>] [--since <rev>] [--version <v>] [--build <n>] [--html <file>] [--name <file>]
//                                [--history <file>] [--text <file>]                   prints the notes (markdown)
//   bun scripts/release-notes.ts prune [--since <rev>]                       deletes (git rm) the fragments and the lead the latest release carried
//   bun scripts/release-notes.ts appcast <appcast.xml> <version> <name>      the appcast item's title becomes the release name when a lead names it
//
// The fragments of a release are those the head has under .changes/unreleased/ and the previous published Mac release's commit does not.
// The lead (.changes/unreleased/lead.md) is the release's when the head's differs from that commit's: its `# <title>` line names the release
// (`v<version> — <title>`, and the version heading after the date), the rest of it heads the notes.
// Nothing is consumed and nothing is committed back: a release runs unattended, and a [skip ci] commit on master would have no `check` run,
// which the deploy poller refuses. --since defaults to that release's target (asked from GitHub), --version to scripts/version.ts.
//
// --history writes the notes the apps bundle (What's new): this release's, then the earlier published Mac releases read from GitHub, newest first, as
// typed JSON (NotesRelease[]). "Maintenance release." entries and releases whose body is not changie output (commit subjects, before 0.21.3) are left out.
// --html is Sparkle's update window: one page with this release's notes and the last ten releases that had notes, each in a <section> keyed by its
// CFBundleVersion (--build); Sparkle 2.5+ marks the installed one and a style hides it and everything older. --text is the plain text of TestFlight's
// "What to Test". A failed GitHub lookup fails the run: guessing "no history" would ship a release that forgot what it told.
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

export type NotesGroup = { kind: string; items: string[] };
/** One release as the apps bundle it: what the What's new sheet and the Settings history read. */
export type NotesRelease = { version: string; date: string; title?: string; groups: NotesGroup[] };
/** A published Mac release with its Sparkle build; `groups` is empty for a maintenance release or a body that is not changie output. */
export type PublishedRelease = NotesRelease & { build: string };

const HISTORY_LIMIT = 50;
const SPARKLE_NOTES_LIMIT = 10;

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

/** The groups of changie's markdown (`### Kind` then `* item`), with the day and title of its `## version - day — title` heading. */
export function parseNotes(markdown: string): {
  version?: string;
  date?: string;
  title?: string;
  groups: NotesGroup[];
} {
  const groups: NotesGroup[] = [];
  let heading: RegExpExecArray | null = null;
  for (const raw of markdown.split("\n")) {
    const line = raw.trim();
    const found = /^## (\S+) - (\d{4}-\d\d-\d\d)(?: — (.+))?$/.exec(line);
    const kind = /^### (.+)$/.exec(line)?.[1];
    if (found && !heading) heading = found;
    else if (kind) groups.push({ kind, items: [] });
    else if (line.startsWith("* ")) groups.at(-1)?.items.push(line.slice(2));
  }
  return {
    ...(heading?.[1] ? { version: heading[1] } : {}),
    ...(heading?.[2] ? { date: heading[2] } : {}),
    ...(heading?.[3] ? { title: heading[3].trim() } : {}),
    groups: groups.filter((g) => g.items.length > 0),
  };
}

type GithubRelease = { tag: string; name: string | null; date: string; body: string | null };

/** The published Mac releases, newest first, with their notes read from the release bodies. A failed lookup throws. */
export function publishedReleases(githubRepo: string, exec: Run = run): PublishedRelease[] {
  const raw = JSON.parse(
    exec("gh", [
      "api",
      `repos/${githubRepo}/releases?per_page=100`,
      "--jq",
      '[.[] | select(.draft | not) | select(.tag_name | startswith("mac-v")) | {tag: .tag_name, name: .name, date: .published_at, body: .body}]',
    ]),
  ) as GithubRelease[];
  const releases: PublishedRelease[] = [];
  for (const { tag, name, date, body } of raw) {
    const tagged = /^mac-v(\d+\.\d+\.\d+)-(\d+)$/.exec(tag);
    if (!tagged?.[1] || !tagged[2]) continue;
    const notes = parseNotes(body ?? "");
    const title = notes.title ?? name?.split(" — ")[1]?.trim();
    releases.push({
      version: tagged[1],
      build: tagged[2],
      date: notes.date ?? date.slice(0, 10),
      ...(title ? { title } : {}),
      groups: notes.groups,
    });
  }
  return releases;
}

/** What the apps bundle: this release when it has notes, then the earlier published ones with notes (one per version), newest first. */
export function historyOf({
  current,
  published,
}: {
  current?: NotesRelease | undefined;
  published: PublishedRelease[];
}): NotesRelease[] {
  const seen = new Set<string>(current ? [current.version] : []);
  const earlier: NotesRelease[] = [];
  for (const { build: _build, ...release } of published) {
    if (release.groups.length === 0 || seen.has(release.version)) continue;
    seen.add(release.version);
    earlier.push(release);
  }
  return [...(current ? [current] : []), ...earlier].slice(0, HISTORY_LIMIT);
}

/** This release as the history holds it; undefined for a maintenance release. */
export function currentRelease(
  markdown: string,
  version: string,
  name: string,
): NotesRelease | undefined {
  const { date, title, groups } = parseNotes(markdown);
  if (groups.length === 0) return undefined;
  const titled = title ?? name.split(" — ")[1]?.trim();
  return {
    version,
    date: date ?? new Date().toISOString().slice(0, 10),
    ...(titled ? { title: titled } : {}),
    groups,
  };
}

const markdownOf = (r: NotesRelease) =>
  [
    `## ${r.version} - ${r.date}${r.title ? ` — ${r.title}` : ""}`,
    ...r.groups.flatMap((g) => ["", `### ${g.kind}`, "", ...g.items.map((i) => `* ${i}`)]),
    "",
  ].join("\n");

const SPARKLE_STYLE =
  "<style>section + section { margin-top: 1.5em; padding-top: 1em; border-top: 1px solid rgba(128, 128, 128, 0.3); } " +
  "section:empty, section.sparkle-installed-version, section.sparkle-installed-version ~ section { display: none; }</style>";

/**
 * Sparkle's update window: this release's notes, then the last ten releases that had notes, each in a section keyed by its CFBundleVersion.
 * Sparkle (2.5 and later) adds `sparkle-installed-version` to the installed build's section and the style hides it and every older one, so
 * a user who skipped versions reads all of them and a current one reads none twice. A release without notes is an empty marker section:
 * without it an installed maintenance build would match nothing and the older notes would show again.
 */
export function sparkleHtml({
  build,
  markdown,
  published,
}: {
  build: string;
  markdown: string;
  published: PublishedRelease[];
}): string {
  const section = (b: string, html: string) =>
    `<section data-sparkle-version="${b}">${html ? `\n${html}` : ""}</section>`;
  const sections = [{ html: section(build, notesHtml(markdown)), hasNotes: true }];
  let withNotes = parseNotes(markdown).groups.length > 0 ? 1 : 0;
  for (const release of published) {
    if (release.build === build) continue;
    if (release.groups.length === 0) {
      sections.push({ html: section(release.build, ""), hasNotes: false });
      continue;
    }
    if (withNotes >= SPARKLE_NOTES_LIMIT) break;
    withNotes += 1;
    sections.push({ html: section(release.build, notesHtml(markdownOf(release))), hasNotes: true });
  }
  // Markers older than the oldest page with notes would hide nothing that shows: an installed build below them reads the whole page.
  while (sections.length > 1 && !sections.at(-1)?.hasNotes) sections.pop();
  return `${SPARKLE_STYLE}\n${sections.map((s) => s.html).join("\n")}\n`;
}

/** TestFlight's "What to Test": the notes of one release as plain text, within the 4000 characters App Store Connect takes. */
export function notesText(markdown: string): string {
  const { title, groups } = parseNotes(markdown);
  if (groups.length === 0) return "Maintenance release.\n";
  const text = [
    ...(title ? [title, ""] : []),
    ...groups.flatMap((g) => [g.kind, ...g.items.map((i) => `• ${i}`), ""]),
  ]
    .join("\n")
    .trim();
  return `${text.length > 4000 ? `${text.slice(0, 3999)}…` : text}\n`;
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
  const githubRepo = process.env["RELEASE_REPO"] || "jkrumm/iris";
  const published =
    opt("html") || opt("history") ? publishedReleases(githubRepo) : ([] as PublishedRelease[]);
  const html = opt("html");
  if (html) {
    const build = opt("build");
    if (!build) throw new Error("--html needs --build <CFBundleVersion>");
    writeFileSync(html, sparkleHtml({ build, markdown, published }));
  }
  const history = opt("history");
  if (history)
    writeFileSync(
      history,
      `${JSON.stringify(historyOf({ current: currentRelease(markdown, version, name), published }), null, 2)}\n`,
    );
  const text = opt("text");
  if (text) writeFileSync(text, notesText(markdown));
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
