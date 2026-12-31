// DEV ONLY. `/harness.html` lists every fixture; `?fixture=<name>&scheme=light|dark` renders one bare (the screenshots).
import "katex/dist/katex.min.css";
import "../doc/document.css?scoped";
import "basalt-ui/tokens.css";
import "../styles.css";
import "./harness.css";
import { install } from "../render";
import type { Scheme } from "../payload";
import { fixtureLocales, fixtures } from "./fixtures";
import { devTheme } from "./theme";

const params = new URLSearchParams(location.search);
const root = document.getElementById("root");
if (!root) throw new Error("missing #root");
install(root);

const names = Object.keys(fixtures);
const initialScheme: Scheme = params.get("scheme") === "dark" ? "dark" : "light";
const state = {
  fixture: params.get("fixture") ?? names[0] ?? "",
  scheme: initialScheme,
  width: params.get("width") ?? (params.has("fixture") ? "full" : "390"),
  locale: params.get("locale"),
};

/** A fixed clock: relative times in the screenshots must not move. The tests and the harness share it. */
const FIXED_NOW = "2026-12-16T18:00:00Z";

const frame = document.getElementById("frame");

function show() {
  const artifact = fixtures[state.fixture];
  if (!artifact) return;
  if (frame) frame.style.width = state.width === "full" ? "100%" : `${state.width}px`;
  const locale = state.locale ?? fixtureLocales[state.fixture] ?? "en";
  window.iris.render({ artifact, theme: devTheme(state.scheme), locale, now: FIXED_NOW });
}

function controls() {
  const bar = document.getElementById("chrome");
  if (!bar) return;
  const select = (label: string, options: string[], value: string, set: (v: string) => void) => {
    const wrap = document.createElement("label");
    wrap.textContent = `${label} `;
    const el = document.createElement("select");
    for (const option of options) el.add(new Option(option, option, false, option === value));
    el.addEventListener("change", () => {
      set(el.value);
      show();
    });
    wrap.append(el);
    bar.append(wrap);
  };
  select("fixture", names, state.fixture, (v) => (state.fixture = v));
  select("scheme", ["light", "dark"], state.scheme, (v) => (state.scheme = v as Scheme));
  select(
    "width",
    ["320", "390", "600", "700", "900", "full"],
    state.width,
    (v) => (state.width = v),
  );
  select("locale", ["en", "de"], state.locale ?? "en", (v) => (state.locale = v));
}

if (!params.has("fixture")) controls();
else document.getElementById("chrome")?.remove();
show();
