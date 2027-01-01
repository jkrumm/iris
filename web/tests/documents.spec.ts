import { expect, test, type Page } from "@playwright/test";
import { openFixture, recordViolations, violations, visual, type Scheme } from "./helpers";

/** Opens an HTML fixture the way the host serves it: its stylesheet in front, the document policy on the response. */
async function openDocument(page: Page, name: string, scheme: Scheme = "light") {
  await recordViolations(page);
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
    .poll(() => violations(page))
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
});

test("a pre.chart draws its chart while the document's own scripts stay off", async ({ page }) => {
  await openDocument(page, "doc-chart", "dark");
  await expect(page.locator(".iris-chart .basalt-chart svg .ts-chart__bar rect")).toHaveCount(3);
  await expect(page.locator("pre.chart").first()).toBeHidden();
  await expect(page.locator(".iris-chart .card-title")).toHaveText("Memos");
  await page.locator("#click").click();
  expect(
    await page.evaluate(() => {
      const flags = window as unknown as Record<string, unknown>;
      return ["inlineRan", "guessedRan", "clickRan"].filter((name) => flags[name] !== undefined);
    }),
  ).toEqual([]);
  // The document names itself as a script: refused before it is fetched.
  expect(await violations(page)).toContainEqual(
    expect.stringMatching(/^script-src-elem .*\/doc\/doc-chart$/),
  );
  // A bad spec, another type and no JSON at all stay readable as code.
  for (const id of ["bad", "other", "broken"]) await expect(page.locator(`#${id}`)).toBeVisible();
  await expect(page.locator(".iris-chart")).toHaveCount(1);
});

test("the chart renderer's stylesheet leaves the document's own look alone", async ({
  context,
}) => {
  // Chromium sets a line with bold text 1 px taller or not from one load to the next (the Playwright image draws bold as a
  // synthetic face of its fallback font), so heights may differ by that pixel. Everything else must be equal.
  const looks = async (url: string) => {
    const page = await context.newPage();
    await page.goto(url);
    await page.waitForLoadState("load");
    await page.evaluate(() => document.fonts.ready);
    const imported = await page.evaluate(() =>
      [...document.styleSheets]
        .flatMap((sheet) => [...sheet.cssRules])
        .reduce(
          (sum, rule) =>
            rule instanceof CSSImportRule ? sum + (rule.styleSheet?.cssRules.length ?? 0) : sum,
          0,
        ),
    );
    const found = await page.evaluate(() =>
      [...document.querySelectorAll("body, body *")].map((el) => {
        const computed = getComputedStyle(el);
        const names = [
          "display",
          "box-sizing",
          "margin",
          "padding",
          "border",
          "width",
          "font-size",
          "font-weight",
          "line-height",
          "list-style-type",
          "color",
          "background-color",
          "text-decoration-line",
        ];
        const rest = names.map((n) => `${n}:${computed.getPropertyValue(n)}`).join(";");
        return { look: `${el.tagName} ${rest}`, height: computed.height };
      }),
    );
    await page.close();
    return { imported, found };
  };
  for (const name of ["report", "doc-legacy"]) {
    const { imported, found: charts } = await looks(`/doc/${name}?charts=1`);
    // Without the chart sheet on this page the comparison below would say nothing.
    expect(imported, name).toBeGreaterThan(0);
    const { found: plain } = await looks(`/doc/${name}`);
    expect(
      charts.map((el) => el.look),
      name,
    ).toEqual(plain.map((el) => el.look));
    const moved = charts.filter(({ height }, i) => {
      const other = plain[i]?.height ?? "";
      // "auto" has no number and must match as text.
      return height !== other && !(Math.abs(parseFloat(height) - parseFloat(other)) < 1.5);
    });
    expect(moved, name).toEqual([]);
  }
});

test("the example report shows its figure with a caption and raises no violation", async ({
  page,
}) => {
  await openDocument(page, "report", "dark");
  expect(
    await page.locator("figure > img").evaluate((img: HTMLImageElement) => img.naturalWidth),
  ).toBeGreaterThan(0);
  expect(await page.locator("figcaption").textContent()).toContain("Median seconds per step");
  expect(await violations(page)).toEqual([]);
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

test("the six document classes take basalt-ui's surfaces and tones in both schemes", async ({
  page,
}) => {
  const seen: string[] = [];
  for (const scheme of ["light", "dark"] as Scheme[]) {
    await openDocument(page, "report", scheme);
    // A token's value as the browser computes a colour, so the checks follow basalt-ui's palette.
    const token = (name: string) =>
      page.evaluate((property) => {
        const probe = document.createElement("span");
        probe.style.color = `var(${property})`;
        document.body.append(probe);
        const { color } = getComputedStyle(probe);
        probe.remove();
        return color;
      }, name);
    const muted = await token("--basalt-ink-muted");
    const face = await token("--basalt-card-face");
    seen.push(face);

    expect(await style(page, ".lead", "color")).toEqual({ color: muted });
    expect(await style(page, ".facts", "display")).toEqual({ display: "grid" });
    expect(await style(page, ".facts > div", "background-color", "border-radius")).toEqual({
      "background-color": face,
      "border-radius": "14px",
    });
    expect(await style(page, ".cards > *", "background-color")).toEqual({
      "background-color": face,
    });
    expect(await style(page, ".callout", "border-radius")).toEqual({ "border-radius": "14px" });
    expect(await style(page, '.badge[data-tone="success"]', "color")).toEqual({
      color: await token("--basalt-good"),
    });
    expect(await style(page, "figcaption", "text-align", "color")).toEqual({
      "text-align": "center",
      color: muted,
    });
  }
  expect(new Set(seen).size).toBe(2);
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
