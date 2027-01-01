import { expect, test } from "bun:test";
import { chartSheet } from "./chartSheet";

test("element and class rules are held inside the chart, through layers and media queries", () => {
  expect(chartSheet("@layer base{*{margin:0}@media (hover:hover){.card:hover{color:red}}}")).toBe(
    "@layer base{@scope (.iris-chart){*{margin:0}}@media (hover:hover){@scope (.iris-chart){.card:hover{color:red}}}}",
  );
});

test("the theme's variables, at-rules and statements stay as they are; fonts go", () => {
  const kept =
    '@layer a,b;:root,:host{--x:1}[data-theme=dark]{--x:2}@property --y{syntax:"}";inherits:false}';
  expect(chartSheet(`${kept}@font-face{font-family:K;src:url(k.woff2)}`)).toBe(kept);
});
