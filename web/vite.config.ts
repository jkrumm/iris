import { readFileSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import tailwindcss from "@tailwindcss/vite";
import react from "@vitejs/plugin-react";
import { defineConfig, type Plugin } from "vite";
import { chartSheet } from "./scripts/chartSheet";

/**
 * The host serves flat files and runs the page as a classic script. This plugin rewrites the emitted
 * entry page: the module script becomes a plain script at the end of <body> (so `window.iris` exists
 * before the host's first `render` call), and `crossorigin` goes (it only matters for CORS fetches).
 */
function classicScript(): Plugin {
  return {
    name: "iris-classic-script",
    enforce: "post",
    transformIndexHtml(html) {
      const script = /\s*<script type="module"[^>]*\ssrc="([^"]+)"[^>]*><\/script>/;
      const src = script.exec(html)?.[1];
      if (!src) return html;
      return html
        .replace(script, "")
        .replace(/\scrossorigin(="[^"]*")?/g, "")
        .replace("</body>", `  <script src="${src}"></script>\n  </body>`);
    },
  };
}

/** Emits `chart.css`, the page's sheet held inside a document's charts (`scripts/chartSheet.ts`). */
function chartStyles(): Plugin {
  return {
    name: "iris-chart-styles",
    enforce: "post",
    generateBundle(_, bundle) {
      const sheet = bundle["artifact.css"];
      if (sheet?.type !== "asset") return;
      this.emitFile({
        type: "asset",
        fileName: "chart.css",
        source: chartSheet(String(sheet.source)),
      });
    },
  };
}

/** KaTeX ships woff2, woff and ttf for each face; the WebViews all read woff2, so only that stays referenced. */
function katexWoff2Only(): Plugin {
  return {
    name: "iris-katex-woff2-only",
    enforce: "pre",
    transform(code, id) {
      if (!id.endsWith("katex.min.css")) return null;
      return code.replace(
        /src:url\((fonts\/[^)]+\.woff2)\) format\("woff2"\),url\([^)]+\) format\("woff"\),url\([^)]+\) format\("truetype"\)/g,
        'src:url($1) format("woff2")',
      );
    },
  };
}

const documentCss = fileURLToPath(new URL("./src/doc/document.css", import.meta.url));
const basaltDist = fileURLToPath(new URL("./node_modules/basalt-ui/dist/", import.meta.url));
const basaltSheetFile = fileURLToPath(new URL("./src/basalt.css", import.meta.url));

/** The basalt-ui modules this page draws. A part added in src/ is added here, or its classes get no CSS. */
const BASALT_PARTS = [
  "cards/row-list",
  "cards/stat-cell",
  "cards/stat-group",
  "charts/parts/bars",
  "charts/parts/lines",
  "charts/parts/waffle",
  "page/callout",
  "ui/card",
  "ui/meter",
  "ui/status",
  "ui/table",
];

/** Those modules and every basalt-ui module they import. */
function basaltModules(): string[] {
  const found = new Set<string>();
  const queue = BASALT_PARTS.map((part) => resolve(basaltDist, `${part}.js`));
  for (let at = queue.pop(); at; at = queue.pop()) {
    if (found.has(at)) continue;
    found.add(at);
    for (const [, specifier = ""] of readFileSync(at, "utf8").matchAll(/from "(\.[^"]+\.js)"/g)) {
      queue.push(resolve(dirname(at), specifier));
    }
  }
  return [...found].toSorted();
}

/**
 * basalt-ui's `tailwind.css` written into `src/basalt.css`, ahead of Tailwind: without its font faces (six files of a font this
 * page does not use) and with a `@source` line per module the parts run, because Tailwind does not scan node_modules and the
 * whole library's classes would not fit the bundle budget.
 */
function basaltSheet(): Plugin {
  const fonts = "@import './fonts.css';\n";
  const line = '@import "basalt-ui/tailwind.css";';
  return {
    name: "iris:basalt-sheet",
    enforce: "pre",
    transform(code, id) {
      if (id !== basaltSheetFile) return null;
      const sheet = readFileSync(join(basaltDist, "css/tailwind.css"), "utf8");
      if (!sheet.includes(fonts) || !code.includes(line)) {
        throw new Error("basalt-ui's tailwind.css or src/basalt.css changed shape");
      }
      const inlined = sheet
        .replace(fonts, "")
        .replaceAll("@import './", `@import '${basaltDist}css/`);
      const sources = basaltModules()
        .map((module) => `@source "${relative(dirname(basaltSheetFile), module)}";`)
        .join("\n");
      // A function, so nothing in the sheet reads as a replacement pattern.
      return code.replace(line, () => `${inlined}\n${sources}\n`);
    },
  };
}

/** basalt-ui's tokens and prose with the prose written for another root than `.basalt-prose`. */
function prose(root: string): string {
  return readFileSync(join(basaltDist, "css/prose.css"), "utf8").replaceAll(".basalt-prose", root);
}

const withoutComments = (css: string): string => css.replace(/\/\*[\s\S]*?\*\/\s*/g, "").trim();

/**
 * The document stylesheet (`src/doc/document.css`) serves two formats. Markdown renders in this page, so the page imports it as
 * `document.css?scoped`: nested under `.markdown`, where `:where(body)` becomes the container itself. An HTML document is served
 * by the host on its own page, so the build also emits the sheet as the flat file `document.css` (comments stripped), which the
 * host puts in front of the document's head content.
 */
function documentStyles(): Plugin {
  return {
    name: "iris-document-styles",
    enforce: "pre",
    transform(code, id) {
      if (!id.endsWith("document.css?scoped")) return null;
      const own = code.replaceAll(":where(body)", ":where(&)");
      return `${prose(".markdown")}\n.markdown {\n${own}\n}\n`;
    },
    generateBundle() {
      const source = readFileSync(documentCss, "utf8");
      const tokens = readFileSync(join(basaltDist, "css/tokens.css"), "utf8");
      this.emitFile({
        type: "asset",
        fileName: "document.css",
        source: `${[tokens, prose("body"), source].map(withoutComments).join("\n")}\n`,
      });
    },
  };
}

// `vite build` makes the production page (index.html). `vite build --mode harness` makes the dev harness
// for the Playwright screenshots; it is never synced into the app bundle.
export default defineConfig(({ mode }) => {
  const harness = mode === "harness";
  return {
    base: "./",
    resolve: {
      alias: { lowlight: fileURLToPath(new URL("./src/doc/lowlight-lite.ts", import.meta.url)) },
    },
    plugins: [
      react(),
      katexWoff2Only(),
      documentStyles(),
      basaltSheet(),
      tailwindcss(),
      classicScript(),
      chartStyles(),
    ],
    build: {
      outDir: process.env.WEB_OUT ?? (harness ? "dist-harness" : "dist"),
      emptyOutDir: true,
      assetsDir: "",
      assetsInlineLimit: 0,
      sourcemap: false,
      cssCodeSplit: false,
      modulePreload: false,
      minify: true,
      target: "es2022",
      reportCompressedSize: false,
      rolldownOptions: {
        input: harness ? "harness.html" : "index.html",
        output: {
          format: "iife",
          inlineDynamicImports: true,
          entryFileNames: harness ? "harness.js" : "artifact.js",
          assetFileNames: (asset) =>
            asset.names.some((name) => name.endsWith(".css"))
              ? harness
                ? "harness.css"
                : "artifact.css"
              : "[name][extname]",
        },
      },
    },
  };
});
