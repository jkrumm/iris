import { expect, test } from "@playwright/test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { openFixture, recordViolations, SHOW_FIXTURES, violations } from "./helpers";
import { chartDocumentPolicy, DOCUMENT_POLICY, HOST_POLICY } from "./policy";

const swift = readFileSync(
  join(
    import.meta.dirname,
    "../../apple/Packages/IrisUI/Sources/IrisUI/Components/Artifact/ArtifactSchemeHandler.swift",
  ),
  "utf8",
);

/** The Swift string literal `static let <name> = "…" + "…"`, concatenated. */
function swiftPolicy(name: "bundledPolicy" | "documentPolicy"): string {
  const declaration =
    new RegExp(`static let ${name} =([\\s\\S]*?)\\n\\s*///`).exec(swift)?.[1] ?? "";
  return [...declaration.matchAll(/"([^"]*)"/g)].map((m) => m[1]).join("");
}

test("the test server sends the host's bundledPolicy, with 'self' for the iris-artifact: scheme", () => {
  const host = swiftPolicy("bundledPolicy");
  expect(host).toContain("default-src 'none'");
  expect(HOST_POLICY).toBe(host.replaceAll("iris-artifact:", "'self'"));
});

test("the test server sends the host's documentPolicy: no script, no network, inline styles and data images", () => {
  const host = swiftPolicy("documentPolicy");
  expect(DOCUMENT_POLICY).toBe(host);
  expect(host).toContain("default-src 'none'");
  expect(host).not.toContain("script-src");
  expect(host).toContain("img-src data:");
});

test("a document with charts gets a nonce for one script, never a scheme or 'unsafe-inline'", () => {
  const declaration = /func chartDocumentPolicy[\s\S]*?\n  }/.exec(swift)?.[0] ?? "";
  const host = [...declaration.matchAll(/"([^"]*)"/g)].map((m) => m[1]).join("");
  expect(chartDocumentPolicy("N")).toBe(
    host.replace("\\(nonce)", "N").replaceAll("iris-artifact:", "'self'"),
  );
  expect(host).toContain("script-src 'nonce-\\(nonce)';");
  expect(host).toContain("default-src 'none'");
});

test("the page's meta CSP lists the same origins as the host header", () => {
  const html = readFileSync(join(import.meta.dirname, "../index.html"), "utf8");
  expect(html).toContain("script-src 'self' iris-artifact:");
  expect(html).toContain("style-src 'self' iris-artifact:");
  expect(swift).toContain('"iris-artifact"');
});

test.describe("no inline style under the policy", () => {
  test.beforeEach(({ page }) => recordViolations(page));

  for (const name of [...SHOW_FIXTURES, "invalid-spec", "invalid-payload"]) {
    test(`${name}: styles go through CSSOM`, async ({ page }) => {
      await openFixture(page, name, "dark");
      const seen = new Set(await violations(page));
      // A chart's engine writes its svg's `style` through innerHTML: refused, and styles.css gives both.
      expect(seen).toEqual(new Set(name.startsWith("chart-") ? ["style-src-attr inline"] : []));
    });
  }

  test("markdown: only KaTeX's inert parse is reported, as style-src-attr", async ({ page }) => {
    await openFixture(page, "markdown", "dark");
    const seen = await violations(page);
    expect(seen.length).toBeGreaterThan(0);
    expect(new Set(seen)).toEqual(new Set(["style-src-attr inline"]));
    // The rendered math still has its layout styles (applied through CSSOM).
    expect(
      await page
        .locator(".katex .katex-strut")
        .first()
        .evaluate((el) => (el as HTMLElement).style.height),
    ).not.toBe("");
  });
});
