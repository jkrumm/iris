# web/ (the artifact page the WebView island loads)

One static page (Vite, React 19, strict TypeScript, bun) that the iOS and Mac WebView island loads from the app bundle. The host calls `window.iris.render({artifact, theme, locale, now})` after load and on change (`src/render.tsx`). Contracts, CSP reasoning, library choices and measurements: `docs/web-renderer.md`; read it before changing the CSP, the bundle shape or a library. Host side: `apple/Packages/IrisUI/AGENTS.md`.

## Build and check

- The bundle is committed. After any change under `web/` run `make web-build` and commit the result with the source: `make check-web` fails on drift ("run make web-build") and above the 900 kB gzip budget.
- Builds are byte-reproducible (exact dependency pins, `bun.lock`, no path or time embedded), so the Linux build equals the macOS one; keep it so.
- Screenshot baselines in `tests/__screenshots__/` are Linux renders. Re-record only with `make web-snapshots` (on the mini too; it copies the tree into the container, see `scripts/web-linux.sh`); the Playwright image tag is `PLAYWRIGHT_VERSION` in the Makefile and must move with the pinned `@playwright/test`.
- `WEB_E2E=0` skips the Playwright e2e in `make check-web` (the lead tier does); screenshots compare only with `WEB_VISUAL=1`.
- `bun run dev` serves a harness (never in the bundle) that renders every `contracts/` fixture plus `web/fixtures/`. `src/dev/theme.json` holds the host's token values: a test here compares its key set with `ArtifactTheme.swift`, `ArtifactThemeTests.swift` compares every value with the host.

## Rules of the page

- Parts are basalt-ui's (`src/basalt.css`, tokens and Tailwind; a new part joins `BASALT_PARTS` in `vite.config.ts`, what stays ours is in `docs/web-renderer.md`); our own CSS uses `var(--iris-*)` and `var(--basalt-*)`, and the host sets the `--iris-*` variables and `data-theme` on `<html>`. Use no `prefers-color-scheme` and no viewport units.
- The page carries no bridge code: the host injects it in an isolated world (`height`, `ready`). Keep `html, body {height: auto; overflow: hidden; margin: 0; background: transparent}` and document height equal to content height; the island has no inner scroll, so nothing is `overflow: auto`.
- The CSP in `index.html` allows no inline `<script>` or `<style>`, no `style="…"` text at runtime (React style objects use CSSOM), no `eval` or `new Function`. The one refused write is the `style` the chart engine puts on its svg through innerHTML: `styles.css` gives both declarations and `csp.spec.ts` allows only that report.
- The host serves only flat names `[A-Za-z0-9._-]+`: the build is one classic IIFE script (no `type="module"`, no `crossorigin`) with unhashed names `index.html`, `artifact.js`, `artifact.css`, `KaTeX_*.woff2`, relative URLs and no sourcemaps (`vite.config.ts` plugins `classicScript`, `katexWoff2Only`).
- A bad payload or invalid spec renders one notice (`src/messages.ts`), never throws and never shows spec content.
- Show specs validate against `contracts/schema/artifacts.show-spec.json` plus the zod refinements JSON Schema cannot express (`src/spec.ts`).
- Markdown never passes raw HTML (no `rehype-raw`); only `data:image/` images render. Do not add `rehype-raw`, `streamdown` or shiki: the size budget and the no-raw-HTML rule rule them out.
- HTML documents never reach this page: the host serves them through its own `.html` entry, and the page takes a `doc` payload only as Markdown. The one part of the bundle a document gets is the chart renderer (`src/documentCharts.tsx`, `chart.css`): `docs/web-renderer.md` §Charts in HTML documents.
- `src/doc/document.css` is the one reading style of Markdown and HTML documents: every selector inside `:where()`, only the classes `docs/artifact-authoring.md` documents (`src/doc/document.test.ts` enforces both), `--iris-*` with fallbacks. The build puts basalt-ui's `tokens.css` and `prose.css` in front of it, emits that flat as `document.css` for the host and nested under `.markdown` for this page. The guide's two reports are `fixtures/report.*`; edit them together.
- Charts are basalt-ui's `Lines`, `Bars` and `Waffle` as svg (`src/show/Chart.tsx`): a gap or a wrong value is filed on basalt-ui, never drawn by hand here. `harness.ts` imports the same styles as `main.tsx`.
- `lowlight` is aliased to `src/doc/lowlight-lite.ts` to keep 37 languages out of the bundle.
