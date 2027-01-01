import { expect, test } from "@playwright/test";
import { openFixture } from "./helpers";

const rows = (labels: string[]) =>
  labels.map((label) => ({
    label,
    tone: "info",
    cells: [
      { value: 0.48, text: "48 %" },
      { value: 1, text: "100 %" },
    ],
    time: "2026-12-16T18:20:00Z",
  }));

for (const width of [320, 390]) {
  test(`meters at ${width} px keep a short name whole and a long word inside the card`, async ({
    page,
  }) => {
    await page.setViewportSize({ width, height: 844 });
    await openFixture(page, "meters");
    const short = ["builder", "reports", "digest"];
    await page.evaluate(
      (spec) => {
        const host = window as unknown as { iris: { render(p: unknown): void } };
        host.iris.render({
          artifact: { kind: "show", spec },
          theme: { scheme: "light" },
          locale: "de",
        });
      },
      {
        type: "meters",
        columns: ["5 hours", "Week", "Resets in"],
        rows: rows([...short, "Donaudampfschifffahrtsgesellschaft"]),
      },
    );
    const names = page.locator(".meters-name");
    await expect(names).toHaveCount(4);
    // One line of text is shorter than two of the 15 px name at line height 1.4.
    for (const index of short.keys()) {
      expect((await names.nth(index).boundingBox())?.height).toBeLessThan(30);
    }
    const table = await page.locator(".meters").boundingBox();
    expect((table?.x ?? 0) + (table?.width ?? width)).toBeLessThanOrEqual(width);
  });

  test(`three full meters at ${width} px keep an eleven letter name whole inside the card`, async ({
    page,
  }) => {
    await page.setViewportSize({ width, height: 844 });
    await openFixture(page, "meters");
    await page.evaluate(
      (spec) => {
        const host = window as unknown as { iris: { render(p: unknown): void } };
        host.iris.render({
          artifact: { kind: "show", spec },
          theme: { scheme: "light" },
          locale: "de",
          now: "2026-12-10T18:20:00Z",
        });
      },
      {
        type: "meters",
        columns: ["5 hours", "Week", "Month", "Resets in"],
        rows: rows(["Abonnements"]).map((row) => ({
          ...row,
          note: "Kontingentverbrauch",
          cells: [1, 1, 1].map((value) => ({ value, text: "100 %" })),
        })),
      },
    );
    expect((await page.locator(".meters-name").boundingBox())?.height).toBeLessThan(30);
    const table = await page.locator(".meters").boundingBox();
    const card = await page.locator(".card").first().boundingBox();
    expect((table?.x ?? 0) + (table?.width ?? width)).toBeLessThan(
      (card?.x ?? 0) + (card?.width ?? 0),
    );
  });
}
