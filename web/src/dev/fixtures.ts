// DEV ONLY: every fixture the harness (and the screenshots) can render.
import type { Artifact } from "../payload";

const show = import.meta.glob<unknown>("../../../contracts/fixtures/artifacts.show-spec.*.json", {
  eager: true,
  import: "default",
});
const files = import.meta.glob<string>("../../fixtures/*", {
  eager: true,
  query: "?raw",
  import: "default",
});

const baseName = (path: string) => path.split("/").pop() ?? path;

/** The fixtures name pictures the way a document does (`iris-image:<name>`); the server would inline them as data URLs. */
const pictures = import.meta.glob<string>("../../fixtures/*.svg", {
  eager: true,
  query: "?raw",
  import: "default",
});
const inlinePictures = (text: string) =>
  text.replace(/iris-image:([a-z0-9-]+)/g, (match, name: string) => {
    const svg = pictures[`../../fixtures/${name}.svg`];
    return svg ? `data:image/svg+xml;base64,${btoa(svg)}` : match;
  });

export const fixtures: Record<string, Artifact> = {};

/** A fixture whose text is German renders in German (relative times, tone words); the harness's locale param overrides. */
export const fixtureLocales: Record<string, string> = {
  "list-german": "de",
  "list-plain": "de",
  usage: "de",
  factory: "de",
  "list-single": "de",
  "stat-words": "de",
  "stat-row": "de",
  "list-mixed": "de",
  "percent-axis": "de",
  "lines-same-tone": "de",
  "board-columns": "de",
};

for (const [path, spec] of Object.entries(show)) {
  const name = baseName(path)
    .replace(/^artifacts\.show-spec\./, "")
    .replace(/\.json$/, "");
  fixtures[name] = { kind: "show", spec };
}
for (const [path, content] of Object.entries(files)) {
  const file = baseName(path);
  if (file === "doc-markdown.md")
    fixtures["markdown"] = { kind: "doc", format: "markdown", title: "Release notes", content };
  if (file === "report.md")
    fixtures["report-markdown"] = {
      kind: "doc",
      format: "markdown",
      title: "Pipeline report",
      content: inlinePictures(content),
    };
  const spec = /^show-(.+)\.json$/.exec(file);
  if (spec?.[1]) fixtures[spec[1]] = { kind: "show", spec: JSON.parse(content) };
  if (file === "invalid-spec.json")
    fixtures["invalid-spec"] = { kind: "show", spec: JSON.parse(content) };
}
fixtures["invalid-payload"] = { kind: "show", spec: { type: "nope" } };
