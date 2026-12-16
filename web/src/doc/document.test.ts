import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";

const source = readFileSync(new URL("./document.css", import.meta.url), "utf8");

/** The preludes of every style rule, at-rules (`@media`) entered. */
function selectors(css: string): string[] {
  const found: string[] = [];
  let at = 0;
  while (at < css.length) {
    const open = css.indexOf("{", at);
    if (open < 0) break;
    let depth = 1;
    let close = open + 1;
    while (depth > 0 && close < css.length) {
      depth += css[close] === "{" ? 1 : css[close] === "}" ? -1 : 0;
      close += 1;
    }
    const prelude = css.slice(at, open).trim();
    if (prelude.startsWith("@")) found.push(...selectors(css.slice(open + 1, close - 1)));
    else found.push(prelude);
    at = close;
  }
  return found;
}

const withoutComments = source.replace(/\/\*[\s\S]*?\*\//g, "");

/** Splits at commas outside parentheses and brackets. */
function parts(prelude: string): string[] {
  const out: string[] = [];
  let depth = 0;
  let current = "";
  for (const char of prelude) {
    if (char === "(" || char === "[") depth += 1;
    if (char === ")" || char === "]") depth -= 1;
    if (char === "," && depth === 0) {
      out.push(current.trim());
      current = "";
    } else current += char;
  }
  out.push(current.trim());
  return out;
}

/** True when the selector is one :where(...) and at most a pseudo-element after it (which has no specificity of its own to lose to). */
function isWhereOnly(selector: string): boolean {
  if (!selector.startsWith(":where(")) return false;
  let depth = 0;
  for (let index = 0; index < selector.length; index += 1) {
    if (selector[index] === "(") depth += 1;
    if (selector[index] === ")") depth -= 1;
    if (selector[index] === ")" && depth === 0) {
      return /^(::[a-z-]+)?$/.test(selector.slice(index + 1));
    }
  }
  return false;
}

describe("the authoring guide", () => {
  const guide = readFileSync(
    new URL("../../../docs/artifact-authoring.md", import.meta.url),
    "utf8",
  );

  test("shows the example reports exactly as the fixtures the tests render", () => {
    for (const name of ["report.html", "report.md"]) {
      const fixture = readFileSync(new URL(`../../fixtures/${name}`, import.meta.url), "utf8");
      expect(guide, name).toContain(fixture.trimEnd());
    }
  });
});

describe("the document stylesheet", () => {
  test("every selector sits inside :where(), so a document's own CSS always wins", () => {
    const all = selectors(withoutComments).flatMap(parts);
    expect(all.length).toBeGreaterThan(40);
    expect(all.filter((selector) => !isWhereOnly(selector))).toEqual([]);
  });

  test("it styles the documented classes and nothing else", () => {
    const classes = new Set(
      [...withoutComments.matchAll(/\.([a-z][a-z-]*)/g)].map((match) => match[1] ?? ""),
    );
    expect([...classes].toSorted((a, b) => a.localeCompare(b))).toEqual([
      "badge",
      "callout",
      "cards",
      "facts",
      "lead",
    ]);
  });

  test("it reads the host's variables and the text size, with light fallbacks", () => {
    expect(withoutComments).toContain("var(--iris-doc-scale, 1)");
    for (const match of withoutComments.matchAll(/var\((--iris-[a-z0-9-]+)(.)/g)) {
      expect(match[2], `${match[1]} has a fallback`).toBe(",");
    }
  });

  test("it makes no network request and loads no script", () => {
    expect(withoutComments).not.toMatch(/url\(|@import|expression\(/);
  });
});
