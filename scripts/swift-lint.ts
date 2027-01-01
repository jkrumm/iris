// The SwiftLint half of `make lint-apple`: the pinned SwiftLint with --strict, minus the breaches in .swiftlint.baseline.json,
// which is never written here. SwiftLint's own --baseline also matches the reason, and the reason of a size rule holds the
// count, so every edit of a file that was already too long (a shorter one too) counted as new. Matched here: rule, file and the
// text of the line, and for file_length (reported on whatever the last line is) rule and file.
import { readFileSync } from "node:fs";
import { join, relative, resolve } from "node:path";

export interface Breach {
  rule: string;
  /** relative to the repo root */
  file: string;
  /** the source line */
  text: string;
}

const key = ({ rule, file, text }: Breach): string =>
  JSON.stringify([rule, file, rule === "file_length" ? "" : text]);

/** Every breach of a key that now has more of them than the baseline holds: which one is the new one cannot be told. */
export function fresh<T extends Breach>(found: readonly T[], baseline: readonly Breach[]): T[] {
  const allowed = new Map<string, number>();
  for (const breach of baseline) allowed.set(key(breach), (allowed.get(key(breach)) ?? 0) + 1);
  const seen = new Map<string, number>();
  for (const breach of found) seen.set(key(breach), (seen.get(key(breach)) ?? 0) + 1);
  return found.filter((breach) => (seen.get(key(breach)) ?? 0) > (allowed.get(key(breach)) ?? 0));
}

interface Reported {
  file: string;
  line: number | null;
  reason: string;
  rule_id: string;
}

interface Recorded {
  text: string;
  violation: { ruleIdentifier: string; location: { file: string } };
}

function run(command: string[]): { out: string; code: number | null } {
  const done = Bun.spawnSync(command, { stdout: "pipe", stderr: "inherit" });
  // null: a signal ended it
  return { out: done.stdout.toString(), code: done.exitCode };
}

function main(): number {
  const root = resolve(import.meta.dir, "..");
  process.chdir(root);
  const tool = run(["bun", "node_modules/basalt-config/src/swift/cli.ts", "tool", "swiftlint"]);
  if (tool.code !== 0) return tool.code ?? 1;
  const lint = run([tool.out.trim(), "lint", "--strict", "--quiet", "--reporter", "json"]);
  // 2 is "breaches found"; anything else that is not 0 (a config it cannot read) is a failure of its own
  if (lint.code !== 0 && lint.code !== 2) {
    process.stdout.write(lint.out);
    return lint.code ?? 1;
  }
  const lines = new Map<string, string[]>();
  const found = (JSON.parse(lint.out) as Reported[]).map((entry) => {
    const file = relative(root, entry.file);
    if (!lines.has(file)) lines.set(file, readFileSync(join(root, file), "utf8").split("\n"));
    const text = lines.get(file)?.[(entry.line ?? 1) - 1] ?? "";
    return { rule: entry.rule_id, file, text, line: entry.line, reason: entry.reason };
  });
  const recorded = JSON.parse(readFileSync(".swiftlint.baseline.json", "utf8")) as Recorded[];
  const breaches = fresh(
    found,
    recorded.map(({ text, violation }) => ({
      rule: violation.ruleIdentifier,
      file: violation.location.file,
      text,
    })),
  );
  for (const { file, line, reason, rule } of breaches)
    console.log(`${file}:${line ?? 1}: ${reason} (${rule})`);
  if (breaches.length === 0) return 0;
  console.log(
    `swift-lint: ${breaches.length} breach(es) beyond .swiftlint.baseline.json (every alike line of a file is listed). Fix the code, or excuse it in place: // swiftlint:disable:next <rule> - <reason>`,
  );
  return 1;
}

if (import.meta.main) process.exit(main());
