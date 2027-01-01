// The stylesheet an HTML document with charts imports: the page's sheet, every rule held inside `.iris-chart`. Imported whole,
// Tailwind's preflight and the page's classes (`.callout`, `.card`) would restyle the document around the chart, layer or not.

/** Where the document's charts are drawn (`src/documentCharts.tsx`). */
export const CHART_SCOPE = ".iris-chart";

/** Splits a minified sheet into its top-level statements: `a{…}` blocks and `@layer x;` lines. Braces in strings do not count. */
function statements(css: string): string[] {
  const found: string[] = [];
  let depth = 0;
  let start = 0;
  for (const match of css.matchAll(
    /"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\\.|\/\*[\s\S]*?\*\/|[{};]/g,
  )) {
    const [token] = match;
    if (token === "{") depth += 1;
    else if (token === "}") depth -= 1;
    else if (token !== ";") continue;
    if (depth === 0) {
      found.push(css.slice(start, match.index + 1).trim());
      start = match.index + 1;
    }
  }
  return found;
}

/** A rule on the root that carries the theme's variables: it has to reach `<html>`. */
const ROOT = /^(?::root|:host|\[data-(?:theme|scheme)[^\]]*\])(?:[:[][^\s>+~]*)?$/;

function scoped(statement: string): string {
  const open = statement.indexOf("{");
  if (open < 0) return statement;
  const head = statement
    .slice(0, open)
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .trim();
  // The charts draw no math, and a document's policy loads no font.
  if (head.startsWith("@font-face")) return "";
  if (/^@(?:layer|media|supports|container)\b/.test(head)) {
    return `${head}{${statements(statement.slice(open + 1, -1))
      .map(scoped)
      .join("")}}`;
  }
  if (head.startsWith("@") || head.split(",").every((part) => ROOT.test(part.trim()))) {
    return statement;
  }
  return `@scope (${CHART_SCOPE}){${statement}}`;
}

export const chartSheet = (css: string): string => statements(css).map(scoped).join("");
