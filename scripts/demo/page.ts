import type { Artifact, Step } from "./scenarios";

/** One rendered picture of an artifact: `scheme` is null for an HTML document, which brings its own styling. */
export interface Picture {
  width: number;
  scheme: "light" | "dark" | null;
  /** PNG bytes as base64. */
  png: string;
}

export interface Shown {
  title: string;
  kind: Artifact["kind"];
  pictures: Picture[];
}

export interface ScenarioResult {
  id: string;
  title: string;
  summary: string;
  steps: Step[];
  shown: Shown[];
  /** The step that failed, when the scenario did. */
  failure?: string;
}

const escape = (text: string) =>
  text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");

const CSS = `
:root{color-scheme:light dark;--bg:#f3f3f6;--panel:#fff;--ink:#262629;--muted:#5b5b61;--line:#dcdce2;--ok:#2c7549;--bad:#b43f3d;--accent:#4374a6}
@media(prefers-color-scheme:dark){:root{--bg:#1d1d20;--panel:#27272a;--ink:#e5e5e9;--muted:#a7a7ac;--line:#3f3f44;--ok:#52c07c;--bad:#fe8178;--accent:#a2c3f0}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.45 -apple-system,system-ui,sans-serif}
header,main{max-width:1500px;margin:0 auto;padding:24px}
h1{margin:0 0 4px;font-size:26px}h2{margin:0 0 6px;font-size:20px}h3{margin:20px 0 8px;font-size:15px}
.meta{color:var(--muted);margin:0}
nav{display:flex;flex-wrap:wrap;gap:8px;margin-top:16px}
nav a{color:var(--accent);text-decoration:none;border:1px solid var(--line);border-radius:6px;padding:2px 10px;background:var(--panel);font-size:13px}
nav a.bad{color:var(--bad);border-color:var(--bad)}
section{display:grid;grid-template-columns:minmax(260px,340px) 1fr;gap:24px;padding:24px 0;border-top:1px solid var(--line)}
@media(max-width:1000px){section{grid-template-columns:1fr}}
.log{list-style:none;margin:12px 0 0;padding:0;font-size:13px}
.log li{display:grid;grid-template-columns:18px 1fr auto;gap:6px;padding:3px 0;border-bottom:1px solid var(--line)}
.log .ms{color:var(--muted)}.log .ok{color:var(--ok)}.log .bad{color:var(--bad);font-weight:700}
.fail{margin-top:12px;color:var(--bad);font-weight:600}
.shot{background:var(--panel);border:1px solid var(--line);border-radius:10px;padding:12px 16px 16px;margin-bottom:16px}
.shot p{margin:0 0 8px;color:var(--muted);font-size:13px}
.row{display:flex;flex-wrap:wrap;gap:12px;align-items:flex-start;margin-bottom:12px}
.pic{margin:0}.pic figcaption{font-size:12px;color:var(--muted);margin-bottom:4px}
.pic img{display:block;max-width:100%;height:auto;border:1px solid var(--line);border-radius:6px}
`;

function stepList(steps: Step[]): string {
  const items = steps.map(
    (step) =>
      `<li><span class="${step.ok ? "ok" : "bad"}">${step.ok ? "&#10003;" : "&#10007;"}</span><span>${escape(step.label)}</span><span class="ms">${step.ms} ms</span></li>`,
  );
  return `<ul class="log">${items.join("")}</ul>`;
}

function pictures(shown: Shown): string {
  const widths = [...new Set(shown.pictures.map((picture) => picture.width))];
  return widths
    .map((width) => {
      const figures = shown.pictures
        .filter((picture) => picture.width === width)
        .map((picture) => {
          const caption = `${width} px, ${picture.scheme ?? "own styling"}`;
          const alt = `${shown.title}: ${caption}`;
          return `<figure class="pic"><figcaption>${escape(caption)}</figcaption><img alt="${escape(alt)}" src="data:image/png;base64,${picture.png}"></figure>`;
        });
      return `<div class="row">${figures.join("")}</div>`;
    })
    .join("");
}

function scenarioSection(result: ScenarioResult): string {
  const shots = result.shown.map(
    (shown) =>
      `<div class="shot"><p>${escape(shown.title)} (${shown.kind === "show" ? "iris-show spec" : "document"})</p>${pictures(shown)}</div>`,
  );
  const failure = result.failure ? `<p class="fail">Failed: ${escape(result.failure)}</p>` : "";
  return `<section id="${escape(result.id)}"><div><h2>${escape(result.title)}</h2><p class="meta">${escape(result.summary)}</p>${stepList(result.steps)}${failure}</div><div>${shots.join("") || '<p class="meta">No artifact.</p>'}</div></section>`;
}

/**
 * The one page `make demo` writes: a header, a link per scenario, then each scenario's step log beside its pictures. Self-contained on
 * purpose: inline style, `data:` images, no script, no link out, so it opens from a file with no network.
 */
export function demoPage(params: { results: ScenarioResult[]; seconds: number }): string {
  const { results, seconds } = params;
  const steps = results.reduce((sum, result) => sum + result.steps.length, 0);
  const links = results.map(
    (result) =>
      `<a class="${result.failure ? "bad" : ""}" href="#${escape(result.id)}">${escape(result.title)}</a>`,
  );
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Iris demo</title><style>${CSS}</style></head>
<body><header><h1>Iris demo</h1><p class="meta">${results.length} scenarios, ${steps} steps asserted, ${seconds} s. Every picture is the web page the apps load, rendered at 390 px and 900 px, light and dark.</p><nav>${links.join("")}</nav></header>
<main>${results.map(scenarioSection).join("")}</main></body></html>
`;
}
