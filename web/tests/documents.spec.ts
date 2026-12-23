import { expect, test, type Page } from "@playwright/test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { openFixture, visual, type Scheme } from "./helpers";

const dist = join(import.meta.dirname, "../dist");

/** Opens an HTML fixture the way the host serves it: its stylesheet in front, the document policy on the response. */
async function openDocument(page: Page, name: string, scheme: Scheme = "light") {
  await page.addInitScript(() => {
    (window as unknown as { __violations: string[] }).__violations = [];
    document.addEventListener("securitypolicyviolation", (event) => {
      (window as unknown as { __violations: string[] }).__violations.push(
        `${event.violatedDirective} ${event.blockedURI}`,
      );
    });
  });
  await page.goto(`/doc/${name}?scheme=${scheme}`);
  await page.evaluate(() => document.fonts.ready);
}

const style = (page: Page, selector: string, ...props: string[]) =>
  page
    .locator(selector)
    .first()
    .evaluate((el, names) => {
      const computed = getComputedStyle(el);
      return Object.fromEntries(names.map((name) => [name, computed.getPropertyValue(name)]));
    }, props);

test("the served page carries the document stylesheet in front of the document's own head content", async ({
  page,
}) => {
  const response = await page.goto("/doc/report?scheme=light");
  const body = (await response?.text()) ?? "";
  const sheet = readFileSync(join(dist, "document.css"), "utf8");
  expect(body).toContain(sheet);
  expect(body.indexOf('<style id="iris-doc">')).toBeLessThan(body.indexOf("<title>"));
  expect(body.indexOf('<style id="iris-doc">')).toBeGreaterThan(body.indexOf("<head>"));
});

test("a document reads at 17 px, 1.5 line height and at most 68 characters a line", async ({
  page,
}) => {
  await page.setViewportSize({ width: 900, height: 900 });
  await openDocument(page, "report");
  expect(await style(page, "body", "font-size", "line-height", "max-width")).toEqual({
    "font-size": "17px",
    "line-height": "25.5px",
    "max-width": expect.stringMatching(/^\d+(\.\d+)?px$/),
  });
  const measure = await page.locator("p.lead").evaluate((el) => {
    const probe = document.createElement("span");
    probe.textContent = "0".repeat(68);
    probe.style.cssText = "position:absolute;visibility:hidden;white-space:nowrap";
    el.parentElement?.append(probe);
    const limit = probe.getBoundingClientRect().width;
    probe.remove();
    return { column: document.body.getBoundingClientRect().width, limit };
  });
  expect(measure.column).toBeLessThanOrEqual(measure.limit + 2 * 24);
  expect(measure.column).toBeLessThan(900);
});

test("a document's own CSS always wins over the stylesheet", async ({ page }) => {
  await openDocument(page, "doc-html", "dark");
  expect(await style(page, "h1", "color", "font-size")).toEqual({
    color: "rgb(67, 116, 166)",
    "font-size": "24px",
  });
  expect(await style(page, "body", "color", "background-color", "margin-top")).toEqual({
    color: "rgb(38, 38, 41)",
    "background-color": "rgb(250, 250, 253)",
    "margin-top": "16px",
  });

  await openDocument(page, "doc-legacy", "dark");
  expect(await style(page, "header", "background-color", "color")).toEqual({
    "background-color": "rgb(122, 46, 46)",
    color: "rgb(255, 255, 255)",
  });
  // The heading inherits the banner's white: the stylesheet gives no element but the body a text colour.
  expect(await style(page, "header h1", "color")).toEqual({ color: "rgb(255, 255, 255)" });
  expect(await style(page, "body", "background-color", "color")).toEqual({
    "background-color": "rgb(244, 239, 226)",
    color: "rgb(27, 42, 27)",
  });
  expect(await style(page, "th", "background-color")).toEqual({
    "background-color": "rgb(46, 90, 122)",
  });
  expect(await style(page, ".note", "background-color")).toEqual({
    "background-color": "rgb(255, 233, 168)",
  });
});

test("a script and a remote image stay blocked, and nothing is requested from outside", async ({
  page,
}) => {
  const requests: string[] = [];
  const failed = new Map<string, string>();
  page.on("request", (request) => requests.push(request.url()));
  page.on("requestfailed", (request) =>
    failed.set(request.url(), request.failure()?.errorText ?? ""),
  );
  await openDocument(page, "doc-hostile");
  // The policy blocks the hostile script and image while the page loads: wait for those two reports, not for a fixed time.
  await page.waitForLoadState("load");
  await expect
    .poll(() => page.evaluate(() => (window as unknown as { __violations: string[] }).__violations))
    .toEqual(
      expect.arrayContaining([
        expect.stringMatching(/^script-src/),
        expect.stringMatching(/^img-src/),
      ]),
    );
  expect(await page.locator("#ran").count()).toBe(0);
  expect(await page.locator("#remote").evaluate((img: HTMLImageElement) => img.naturalWidth)).toBe(
    0,
  );
  // The browser may report the attempt, but the policy ends it before any connection.
  for (const url of requests.filter((u) => u.includes("example.com"))) {
    expect(failed.get(url), url).toMatch(/csp/i);
  }
  const violations = await page.evaluate(
    () => (window as unknown as { __violations: string[] }).__violations,
  );
  expect(violations.some((v) => v.startsWith("script-src"))).toBe(true);
  expect(violations.some((v) => v.startsWith("img-src"))).toBe(true);
});

test("the example report shows its figure with a caption and raises no violation", async ({
  page,
}) => {
  await openDocument(page, "report", "dark");
  expect(
    await page.locator("figure > img").evaluate((img: HTMLImageElement) => img.naturalWidth),
  ).toBeGreaterThan(0);
  expect(await page.locator("figcaption").textContent()).toContain("Median seconds per step");
  expect(
    await page.evaluate(() => (window as unknown as { __violations: string[] }).__violations),
  ).toEqual([]);
});

test("tables turn into records on a phone and stay tables on a wide screen", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await openDocument(page, "report");
  expect(await style(page, "tbody tr", "display")).toEqual({ display: "block" });
  expect(await style(page, "thead", "width")).toEqual({ width: "1px" });
  await page.setViewportSize({ width: 900, height: 844 });
  expect(await style(page, "tbody tr", "display")).toEqual({ display: "table-row" });
});

test("a table without data-label stays a table on a phone: an old document keeps its layout", async ({
  page,
}) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await openDocument(page, "doc-legacy");
  expect(await style(page, "td", "display")).toEqual({ display: "table-cell" });
});

test("Markdown tables carry their column labels and a titled picture is a figure", async ({
  page,
}) => {
  await openFixture(page, "report-markdown", "light");
  expect(await page.locator("td").nth(1).getAttribute("data-label")).toBe("Median");
  expect(await page.locator(".markdown figure > figcaption").textContent()).toContain(
    "Act is more than half",
  );
  expect(await style(page, ".markdown", "font-size", "line-height")).toEqual({
    "font-size": "17px",
    "line-height": "25.5px",
  });
});

// Baselines are Linux renders (make web-snapshots); other hosts skip the comparison (WEB_VISUAL=0).
test.describe("screenshots", () => {
  test.skip(!visual, "visual baselines are Linux-only (WEB_VISUAL=0)");

  for (const scheme of ["light", "dark"] as Scheme[]) {
    for (const width of [390, 900]) {
      for (const name of ["report", "doc-legacy"]) {
        test(`${name} ${width}px ${scheme}`, async ({ page }) => {
          await page.setViewportSize({ width, height: 844 });
          await openDocument(page, name, scheme);
          await expect(page).toHaveScreenshot(`document-${name}-${width}-${scheme}.png`, {
            fullPage: true,
          });
        });
      }
      test(`report-markdown ${width}px ${scheme}`, async ({ page }) => {
        await page.setViewportSize({ width, height: 844 });
        await openFixture(page, "report-markdown", scheme);
        await expect(page.locator("#root")).toHaveScreenshot(
          `document-report-markdown-${width}-${scheme}.png`,
        );
      });
    }
  }
});
