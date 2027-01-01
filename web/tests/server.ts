// Static server for the Playwright tests: the production build at `/`, the harness build at `/harness/`.
// It sends the header the real host sends with every bundled response, so the tests see the same policy.
import { readFileSync } from "node:fs";
import { extname, join, normalize } from "node:path";
import { devTheme } from "../src/dev/theme";
import { chartDocumentPolicy, DOCUMENT_POLICY, HOST_POLICY } from "./policy";
import { injectCharts, injectDocumentStyle } from "./document-style";

const TYPES: Record<string, string> = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".woff2": "font/woff2",
};

const webRoot = join(import.meta.dir, "..");

/**
 * The host's HTML document page (ArtifactSchemeHandler, `iris-artifact://doc/page`): the fixture with the document stylesheet in
 * front of its head content, served under the document policy. The island's bridge sets the --iris-* variables on <html> at document
 * start; here a style element in the page does the same.
 */
function documentPage(name: string, scheme: string, forced: boolean): Response {
  const file = join(webRoot, "fixtures", `${name}.html`);
  if (!/^[a-z0-9-]+$/.test(name) || !Bun.file(file).size)
    return new Response("Not found", { status: 404 });
  const theme = devTheme(scheme === "dark" ? "dark" : "light");
  const variables = Object.entries(theme.vars ?? {})
    .map(([key, value]) => `${key}: ${value};`)
    .join(" ");
  const css = readFileSync(join(webRoot, "dist", "document.css"), "utf8");
  const page = readFileSync(file, "utf8").replace(
    /iris-image:([a-z0-9-]+)/g,
    (_, picture: string) =>
      `data:image/svg+xml;base64,${readFileSync(join(webRoot, "fixtures", `${picture}.svg`)).toString("base64")}`,
  );
  // The bridge also names the scheme on <html>, which basalt-ui's tokens read.
  const body = injectDocumentStyle(
    page,
    `:root { color-scheme: ${scheme}; ${variables} }\n${css}`,
  ).replace(/<html(?=[\s>])/i, `<html data-theme="${scheme}"`);
  // Like the host: a document with a `pre.chart` gets the renderer under a nonce (`charts=1` forces it on one without).
  const charts = forced || /<pre[^>]*\sclass="chart"/.test(page);
  const nonce = crypto.randomUUID();
  return new Response(charts ? injectCharts(body, nonce) : body, {
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Content-Security-Policy": charts ? chartDocumentPolicy(nonce) : DOCUMENT_POLICY,
      "X-Content-Type-Options": "nosniff",
      "Cache-Control": "no-store",
    },
  });
}

export function serve(port: number) {
  return Bun.serve({
    port,
    async fetch(request) {
      const { pathname, searchParams } = new URL(request.url);
      if (pathname.startsWith("/doc/")) {
        return documentPage(
          pathname.slice("/doc/".length),
          searchParams.get("scheme") ?? "light",
          searchParams.has("charts"),
        );
      }
      const harness = pathname.startsWith("/harness/");
      const dir = join(webRoot, harness ? "dist-harness" : "dist");
      const rel = harness ? pathname.slice("/harness/".length) : pathname.slice(1);
      const name = rel === "" ? "index.html" : rel;
      if (!/^[A-Za-z0-9._-]+$/.test(name) || normalize(name) !== name) {
        return new Response("Not found", { status: 404 });
      }
      const file = Bun.file(join(dir, name));
      if (!(await file.exists())) return new Response("Not found", { status: 404 });
      return new Response(file, {
        headers: {
          "Content-Type": TYPES[extname(name)] ?? "application/octet-stream",
          "Content-Security-Policy": HOST_POLICY,
          "X-Content-Type-Options": "nosniff",
          "Cache-Control": "no-store",
        },
      });
    },
  });
}

if (import.meta.main) {
  const port = Number(process.env.PORT ?? 4173);
  serve(port);
  console.log(`serving on ${port}`);
}
