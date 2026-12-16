import { join } from "node:path";
import type { Artifact } from "./scenarios";
import type { Picture } from "./page";

const WEB = join(import.meta.dir, "..", "..", "web");

/** web/'s own static server (the host's CSP header on the built page) and its dev theme tokens, loaded by path: they are web/'s code, not this tree's. */
interface WebModules {
  serve(port: number): { port: number | undefined; stop(force: boolean): Promise<void> };
  devTheme(scheme: "light" | "dark"): unknown;
}

async function loadWeb(): Promise<WebModules> {
  const [server, theme] = (await Promise.all([
    import(join(WEB, "tests", "server.ts")),
    import(join(WEB, "src", "dev", "theme.ts")),
  ])) as [Pick<WebModules, "serve">, Pick<WebModules, "devTheme">];
  return { serve: server.serve, devTheme: theme.devTheme };
}

/** Two animation frames: layout and paint have settled. Page code is passed as text because this tree has no DOM types. */
const SETTLE =
  "new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done())))";

/** A pinned clock, so "in 3 days" reads the same in every run. */
const NOW = "2026-12-16T18:00:00Z";

/** What the host serves an HTML document with (ArtifactSchemeHandler.documentPolicy): inline style, no script, no network. */
const DOCUMENT_POLICY =
  "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";

/** The sizes of the two hosts' islands: a phone's width and a Mac window's. */
const VIEWS = [
  { width: 390, scale: 2 },
  { width: 900, scale: 1 },
] as const;

const SCHEMES = ["light", "dark"] as const;

interface Page {
  goto(url: string): Promise<unknown>;
  setViewportSize(size: { width: number; height: number }): Promise<void>;
  evaluate(expression: string): Promise<unknown>;
  waitForFunction(expression: string): Promise<unknown>;
  screenshot(options: {
    fullPage: boolean;
    type: "png";
    clip: { x: number; y: number; width: number; height: number };
  }): Promise<Uint8Array>;
}

interface Browser {
  newContext(options: {
    deviceScaleFactor: number;
    viewport: { width: number; height: number };
    locale: string;
    timezoneId: string;
    reducedMotion: "reduce";
  }): Promise<{ newPage(): Promise<Page>; close(): Promise<void> }>;
  close(): Promise<void>;
}

export interface Renderer {
  /** Renders one artifact in every view and scheme. Calls queue: one page renders at a time. */
  render(artifact: Artifact, locale: string): Promise<Picture[]>;
  close(): Promise<void>;
}

/**
 * Opens Chromium (the one `web/` installs for its own Playwright tests) and the built page `web/dist`: a show spec or a Markdown document
 * goes through `window.iris.render` as the apps' host calls it; an HTML document is served the way the host serves it, on its own page.
 * `web/node_modules` holds Playwright, so the import is by path.
 */
export async function openRenderer(): Promise<Renderer> {
  const playwright = (await import(join(WEB, "node_modules", "playwright-core", "index.mjs"))) as {
    chromium: { launch(): Promise<Browser> };
  };
  const web = await loadWeb();
  const server = web.serve(0);
  const documents = new Map<string, string>();
  const docServer = Bun.serve({
    port: 0,
    fetch(request) {
      const html = documents.get(new URL(request.url).pathname);
      if (html === undefined) return new Response("Not found", { status: 404 });
      return new Response(html, {
        headers: {
          "content-type": "text/html; charset=utf-8",
          "content-security-policy": DOCUMENT_POLICY,
        },
      });
    },
  });
  const browser = await playwright.chromium.launch();
  const contexts = await Promise.all(
    VIEWS.map(async (view) => ({
      view,
      context: await browser.newContext({
        deviceScaleFactor: view.scale,
        viewport: { width: view.width, height: 800 },
        locale: "en-US",
        timezoneId: "UTC",
        reducedMotion: "reduce",
      }),
    })),
  );
  const pages = await Promise.all(
    contexts.map(async ({ view, context }) => {
      const page = await context.newPage();
      await page.goto(`http://127.0.0.1:${server.port}/index.html`);
      await page.waitForFunction('typeof window.iris === "object"');
      return { view, page };
    }),
  );

  let queue: Promise<unknown> = Promise.resolve();
  let documentCount = 0;

  /** The picture is as tall as the content (the island has no inner scroll), not as the browser window. */
  async function capture(page: Page, width: number): Promise<string> {
    const measured = await page.evaluate(
      "Math.ceil(document.documentElement.getBoundingClientRect().height)",
    );
    const height = Math.max(40, Number(measured));
    const bytes = await page.screenshot({
      fullPage: true,
      type: "png",
      clip: { x: 0, y: 0, width, height },
    });
    return Buffer.from(bytes).toString("base64");
  }

  async function shoot(artifact: Artifact, locale: string): Promise<Picture[]> {
    const pictures: Picture[] = [];
    for (const { view, page } of pages) {
      if (artifact.kind === "doc" && artifact.format === "html") {
        const path = `/doc-${documentCount++}`;
        documents.set(path, artifact.content);
        await page.goto(`http://127.0.0.1:${docServer.port}${path}`);
        await page.evaluate(SETTLE);
        pictures.push({ width: view.width, scheme: null, png: await capture(page, view.width) });
        await page.goto(`http://127.0.0.1:${server.port}/index.html`);
        continue;
      }
      for (const scheme of SCHEMES) {
        const payload = { artifact, theme: web.devTheme(scheme), locale, now: NOW };
        await page.evaluate(`window.iris.render(${JSON.stringify(payload)})`);
        await page.evaluate(`document.fonts.ready.then(() => ${SETTLE})`);
        // The page's own background is transparent in the host; the picture needs the island's ground.
        await page.evaluate('document.documentElement.style.background = "var(--iris-bg)"');
        pictures.push({ width: view.width, scheme, png: await capture(page, view.width) });
      }
    }
    return pictures;
  }

  return {
    render(artifact, locale) {
      const result = queue.then(() => shoot(artifact, locale));
      queue = result.catch(() => undefined);
      return result;
    },
    async close() {
      await queue;
      await browser.close();
      await server.stop(true);
      await docServer.stop(true);
    },
  };
}
