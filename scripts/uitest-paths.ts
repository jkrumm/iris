// The path filter of apple.yml and how a changed file matches it, for scripts/uitest-select.ts.
import { readFileSync } from "node:fs";

/** Does a changed file run the workflow? GitHub's path filter: a `!` glob excludes what the globs before it matched, a later positive glob puts it back. */
export function matchesPaths(globs: string[], files: string[]): boolean {
  const compiled = globs.map((glob) =>
    glob.startsWith("!")
      ? { exclude: true, glob: new Bun.Glob(glob.slice(1)) }
      : { exclude: false, glob: new Bun.Glob(glob) },
  );
  return files.some((file) => {
    let matched = false;
    for (const { exclude, glob } of compiled) {
      if (glob.match(file)) matched = !exclude;
    }
    return matched;
  });
}

const APPLE_WORKFLOW = ".github/workflows/apple.yml";

/** The `pull_request` path filter of the workflow file (`push` holds the same list); null when it cannot be read. */
export function readApplePaths(workflow = APPLE_WORKFLOW): string[] | null {
  try {
    const doc = Bun.YAML.parse(readFileSync(workflow, "utf8")) as {
      on?: { pull_request?: { paths?: string[] } };
    };
    return doc.on?.pull_request?.paths ?? null;
  } catch {
    return null;
  }
}
