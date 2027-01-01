import { flushSync } from "react-dom";
import { createRoot } from "react-dom/client";
import { DEFAULT_LOCALE, isLocale } from "./payload";
import { ChartView } from "./show/Chart";
import { FormatContext } from "./show/format";
import { parseSpec, type ChartSpec } from "./spec";

/** What one document draws; a `pre.chart` after these stays code. */
const MAX_CHARTS = 12;

function chartSpec(pre: Element): ChartSpec | null {
  try {
    const spec = parseSpec(JSON.parse(pre.textContent ?? ""));
    return spec?.type === "chart" ? spec : null;
  } catch {
    return null;
  }
}

/**
 * Draws the charts of an HTML document: every `<pre class="chart">` holding a chart show spec gets the chart in a div after
 * it and is hidden. Anything else stays as written, and so does a pre whose chart fails to render.
 */
export function drawDocumentCharts(localeTag: string | undefined): void {
  const named = localeTag || document.documentElement.lang;
  const locale = isLocale(named) ? named : DEFAULT_LOCALE;
  const format = { locale, now: Date.now() };
  for (const pre of [...document.querySelectorAll<HTMLElement>("pre.chart")].slice(0, MAX_CHARTS)) {
    const spec = chartSpec(pre);
    if (!spec) continue;
    const host = document.createElement("div");
    host.className = "iris-chart";
    // The space the document stylesheet gives a figure: the chart sheet reaches only inside this element.
    host.style.margin = "1.1em 0";
    pre.after(host);
    let failed = false;
    const root = createRoot(host, {
      onUncaughtError: () => {
        failed = true;
        host.remove();
        pre.style.display = "";
      },
    });
    flushSync(() =>
      root.render(
        <FormatContext value={format}>
          {spec.title ? <p className="card-title">{spec.title}</p> : null}
          <ChartView spec={spec} />
        </FormatContext>,
      ),
    );
    // Not the `hidden` attribute: a document's or the stylesheet's own `display` on `pre` would override it.
    if (!failed) pre.style.display = "none";
  }
}
