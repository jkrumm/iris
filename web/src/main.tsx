import "katex/dist/katex.min.css";
import "./basalt.css";
import "./doc/document.css?scoped";
import "./styles.css";
import { drawDocumentCharts } from "./documentCharts";
import { install } from "./render";

// The host puts this script into an HTML document with charts and names the reader's language on the tag; the bundled page's
// tag has none. A document's own `id="root"` therefore does not turn it into the bundled page.
const locale = (document.currentScript as HTMLScriptElement | null)?.dataset["locale"];
const container = document.getElementById("root");
if (locale === undefined && container) install(container);
else drawDocumentCharts(locale);
