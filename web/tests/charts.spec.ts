import { expect, test, type Page } from "@playwright/test";
import { openFixture, settled } from "./helpers";

const FIXTURES = [
  "chart-bar",
  "chart-line",
  "chart-area",
  "chart-pie",
  "chart-time",
  "chart-legend",
];

/** What the marks are painted with: an unset token leaves a mark black, or a line unpainted. */
function paints(page: Page) {
  return page
    .locator(".chart svg .ts-chart__marks :is(rect, path, circle):not(defs *)")
    .evaluateAll((marks) =>
      marks.map((mark) => {
        const style = getComputedStyle(mark);
        return style.fill === "none" ? style.stroke : style.fill;
      }),
    );
}

/** Renders a chart no fixture has. */
async function renderChart(page: Page, spec: Record<string, unknown>) {
  await openFixture(page, "chart-bar");
  await page.evaluate((chart) => {
    window.iris.render({
      artifact: { kind: "show", spec: { type: "chart", ...chart } },
      theme: { scheme: "light" },
      locale: "en",
    });
  }, spec);
  await settled(page);
}

const parts = (count: number) => ({
  kind: "pie",
  x: Array.from({ length: count }, (_, i) => `part ${i + 1}`),
  series: [{ name: "parts", values: Array.from({ length: count }, () => 1) }],
});

for (const mode of ["light", "dark", "more contrast"] as const) {
  for (const name of FIXTURES) {
    test(`${name} draws painted svg marks in ${mode}`, async ({ page }) => {
      if (mode === "more contrast") await page.emulateMedia({ contrast: "more" });
      await openFixture(page, name, mode === "dark" ? "dark" : "light");
      const seen = await paints(page);
      expect(seen.length).toBeGreaterThan(0);
      expect(seen.filter((paint) => paint === "none" || paint === "rgb(0, 0, 0)")).toEqual([]);
    });
  }
}

test("repeated labels keep all bars", async ({ page }) => {
  await renderChart(page, {
    kind: "bar",
    x: ["Mon", "Mon", "Mon"],
    series: [{ name: "memos", values: [1, 2, 3] }],
  });
  await expect(page.locator(".chart .ts-chart__bar rect")).toHaveCount(3);
});

test("a pie is a waffle up to 8 parts and bars above", async ({ page }) => {
  await renderChart(page, parts(8));
  await expect(page.locator(".chart .ts-chart__waffle")).toHaveCount(1);
  await renderChart(page, parts(9));
  await expect(page.locator(".chart .ts-chart__waffle")).toHaveCount(0);
  await expect(page.locator(".chart .ts-chart__bar rect")).toHaveCount(9);
});

test("three lines without a legend show their three names inside the chart", async ({ page }) => {
  await openFixture(page, "chart-legend");
  const names = page.locator(".chart svg .ts-chart__text text");
  await expect(names).toHaveText(["builder", "reviewer", "lead"]);
  const chart = await page.locator(".chart").boundingBox();
  for (const name of await names.all()) {
    const box = await name.boundingBox();
    expect(box?.width).toBeGreaterThan(0);
    expect((box?.x ?? 0) + (box?.width ?? 0)).toBeLessThanOrEqual(
      (chart?.x ?? 0) + (chart?.width ?? 0),
    );
  }
});

test.describe("on a short touch page", () => {
  test.use({ hasTouch: true, isMobile: true, viewport: { width: 390, height: 240 } });

  test("the chart keeps its height", async ({ page }) => {
    await openFixture(page, "chart-bar");
    expect(await page.evaluate(() => matchMedia("(pointer: coarse)").matches)).toBe(true);
    const box = await page.locator(".chart [data-basalt-box] > div").boundingBox();
    expect(box?.height).toBe(220);
  });
});

test("lines that share a tone each have their own colour, and a percent axis ends at 100", async ({
  page,
}) => {
  await renderChart(page, {
    kind: "line",
    unit: "%",
    x: ["a", "b", "c"],
    series: [
      { name: "one", tone: "info", values: [10, 40, 98] },
      { name: "two", tone: "info", values: [20, 30, 60] },
    ],
  });
  expect(new Set(await paints(page)).size).toBe(2);
  const ticks = await page.locator(".chart svg text").allTextContents();
  const numbers = ticks.map(Number).filter((tick) => !Number.isNaN(tick));
  expect(Math.max(...numbers)).toBe(100);
});
