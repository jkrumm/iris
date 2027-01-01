import { expect, test } from "@playwright/test";
import { openFixture } from "./helpers";

// A host that shows the title itself sets data-titled (`ArtifactWebPage.swift`); a page nobody frames has no such attribute.

test("a page no host frames keeps its title", async ({ page }) => {
  await openFixture(page, "board");
  await expect(page.locator(".card > .card-title")).toBeVisible();
});

test("a titled host gets no second title, and a board keeps its block titles", async ({ page }) => {
  await openFixture(page, "board");
  await page.evaluate(() => document.documentElement.setAttribute("data-titled", ""));
  await expect(page.locator(".card > .card-title")).toBeHidden();
  await expect(page.locator(".board-block-title").first()).toBeVisible();
});

test("a titled plain list draws its title nowhere", async ({ page }) => {
  await openFixture(page, "list-plain");
  const title = await page.locator(".card > .card-title").innerText();
  await page.evaluate(() => document.documentElement.setAttribute("data-titled", ""));
  await expect(page.getByText(title, { exact: true }).filter({ visible: true })).toHaveCount(0);
});
