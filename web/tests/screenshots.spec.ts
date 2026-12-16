import { expect, test } from "@playwright/test";
import {
  ALL_FIXTURES,
  BLOCK_FIXTURES,
  BLOCK_WIDTHS,
  openFixture,
  visual,
  type Scheme,
} from "./helpers";

// Baselines are Linux renders (make web-snapshots); other hosts skip the comparison (WEB_VISUAL=0).
test.skip(!visual, "visual baselines are Linux-only (WEB_VISUAL=0)");

const blocks: readonly string[] = BLOCK_FIXTURES;
const SCREENSHOT_FIXTURES = ALL_FIXTURES.filter(
  (name) => name !== "invalid-payload" && !blocks.includes(name),
);

for (const scheme of ["light", "dark"] as Scheme[]) {
  for (const name of SCREENSHOT_FIXTURES) {
    test(`${name} ${scheme}`, async ({ page }) => {
      await openFixture(page, name, scheme);
      await expect(page.locator("#root")).toHaveScreenshot(`${name}-${scheme}.png`);
    });
  }

  // The viewport is the island's width: the page lays out for it (container query, table or records).
  for (const name of BLOCK_FIXTURES) {
    for (const width of BLOCK_WIDTHS) {
      test(`${name} ${width}px ${scheme}`, async ({ page }) => {
        await page.setViewportSize({ width, height: 844 });
        await openFixture(page, name, scheme);
        await expect(page.locator("#root")).toHaveScreenshot(`${name}-${width}-${scheme}.png`);
      });
    }
  }
}
