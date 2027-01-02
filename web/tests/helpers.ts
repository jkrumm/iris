import type { Page } from "@playwright/test";

export const SHOW_FIXTURES = [
  "table",
  "chart-bar",
  "chart-line",
  "chart-area",
  "chart-pie",
  "chart-time",
  "meters",
  "meters-progress",
  "stat",
  "list",
  "callout",
] as const;
/** The block styling fixtures: screenshotted at 320, 390 and 700 px (the width is the viewport). */
export const BLOCK_FIXTURES = [
  "board",
  "table-wide",
  "list-german",
  "list-plain",
  "tones",
  "callouts",
  "usage",
  "factory",
  "list-single",
  "stat-words",
  "stat-row",
  "list-mixed",
  "percent-axis",
  "lines-same-tone",
  "board-columns",
] as const;
export const BLOCK_WIDTHS = [320, 390, 700] as const;
export const ALL_FIXTURES = [
  ...SHOW_FIXTURES,
  ...BLOCK_FIXTURES,
  "markdown",
  "invalid-spec",
  "invalid-payload",
] as const;
export type Scheme = "light" | "dark";

export const visual = process.env.WEB_VISUAL !== "0";

/** Opens the harness page bare (no controls) and renders one fixture through window.iris.render. */
export async function openFixture(page: Page, name: string, scheme: Scheme = "light") {
  await page.goto(`/harness/harness.html?fixture=${name}&scheme=${scheme}`);
  await settled(page);
}

/** The render is synchronous; this waits for fonts and a chart's first paint. */
export async function settled(page: Page) {
  await page.waitForFunction(() => (document.getElementById("root")?.children.length ?? 0) > 0);
  await page.evaluate(() => document.fonts.ready);
  await page.evaluate(
    () =>
      new Promise<void>((done) => requestAnimationFrame(() => requestAnimationFrame(() => done()))),
  );
}

type ViolationWindow = { __violations: string[] };

/** Collects every CSP violation of each page loaded from now on; read them with `violations`. */
export async function recordViolations(page: Page) {
  await page.addInitScript(() => {
    const seen: string[] = [];
    (window as unknown as ViolationWindow).__violations = seen;
    document.addEventListener("securitypolicyviolation", (event) => {
      seen.push(`${event.violatedDirective} ${event.blockedURI}`);
    });
  });
}

export const violations = (page: Page) =>
  page.evaluate(() => (window as unknown as ViolationWindow).__violations);

/**
 * Stand-in for the host's injected script (see docs/research/2026-11-webview-island.md): a ResizeObserver on <html>
 * and <body> measuring documentElement.getBoundingClientRect().height, recorded on window.__heights.
 */
export async function installHostStandIn(page: Page) {
  await page.addInitScript(() => {
    const heights: number[] = [];
    (window as unknown as { __heights: number[] }).__heights = heights;
    const measure = () => {
      const height = Math.ceil(document.documentElement.getBoundingClientRect().height);
      if (heights.at(-1) !== height) heights.push(height);
    };
    document.addEventListener("DOMContentLoaded", () => {
      const observer = new ResizeObserver(measure);
      observer.observe(document.documentElement);
      observer.observe(document.body);
      measure();
    });
    (window as unknown as { __measure: () => void }).__measure = measure;
  });
}
