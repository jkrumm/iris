import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { Scheme } from "../payload";
import { devVars } from "./theme";

const read = (path: string) => readFileSync(join(import.meta.dir, path), "utf8");
const swift = read(
  "../../../apple/Packages/IrisUI/Sources/IrisUI/Components/Artifact/ArtifactTheme.swift",
);
const tokens = read(
  "../../../apple/Packages/IrisUI/Sources/IrisUI/Theme/BasaltTokens.generated.swift",
);

// Code-unit order, the one `toSorted()` gives the `Object.keys` below.
const byCodeUnit = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);
const hostNames = [...swift.matchAll(/"(--iris-[a-z0-9-]+)"/g)]
  .flatMap((m) => (m[1] ? [m[1]] : []))
  .toSorted(byCodeUnit);

test("the dev theme has exactly the variables the host emits", () => {
  expect(hostNames.length).toBeGreaterThan(30);
  expect(Object.keys(devVars("light")).toSorted()).toEqual(hostNames);
  expect(Object.keys(devVars("dark")).toSorted()).toEqual(hostNames);
});

// What the host wires: the variable each colour token feeds, and each size token, as ArtifactTheme.swift writes them.
const hostColors = new Map(
  [...swift.matchAll(/"(--iris-[a-z0-9-]+)": color\(Colors\.(\w+)\)/g)].map((m) => [
    m[2] ?? "",
    m[1] ?? "",
  ]),
);
const hostSizes = [
  ...swift.matchAll(/"(--iris-[a-z0-9-]+)": px\(BasaltTokens\.(\w+)\.(\w+)\)/g),
].map((m) => ({ variable: m[1] ?? "", enumName: m[2] ?? "", token: m[3] ?? "" }));

// The generated Swift tokens, resolved the way ArtifactTheme.swift writes them to CSS.
type Rgba = { red: number; green: number; blue: number; alpha: number };
type Pair = { light: Rgba; dark: Rgba };
const rgba = (literal: string): Rgba => {
  const [red, green, blue, alpha] = [...literal.matchAll(/: ([\d.]+)/g)].map((m) => Number(m[1]));
  return { red: red ?? 0, green: green ?? 0, blue: blue ?? 0, alpha: alpha ?? 1 };
};
const byte = (component: number) => Math.round(Math.min(Math.max(component, 0), 1) * 255);
const trimmed = (value: number) => value.toFixed(3).replace(/0+$/, "").replace(/\.$/, "");
const css = (c: Rgba) =>
  c.alpha < 1
    ? `rgba(${byte(c.red)}, ${byte(c.green)}, ${byte(c.blue)}, ${trimmed(c.alpha)})`
    : `rgb(${byte(c.red)}, ${byte(c.green)}, ${byte(c.blue)})`;

const colorPairs = new Map(
  [
    ...tokens.matchAll(
      /static let (\w+) = ColorPair\(\s*light: (RGBA\([^)]*\)),\s*dark: (RGBA\([^)]*\))\)/g,
    ),
  ].map((m): [string, Pair] => [m[1] ?? "", { light: rgba(m[2] ?? ""), dark: rgba(m[3] ?? "") }]),
);
const sizeValues = new Map(
  ["Radius", "Spacing", "TextSize"].flatMap((enumName) => {
    const start = tokens.indexOf(`enum ${enumName} {`);
    const body = tokens.slice(start, tokens.indexOf("\n  }", start));
    return [...body.matchAll(/static let (\w+): Double = ([\d.]+)/g)].map((m): [string, string] => [
      `${enumName}.${m[1]}`,
      `${Number(m[2])}px`,
    ]);
  }),
);

test("the host wires exactly the colour tokens basalt-ui resolves", () => {
  expect(hostColors.size).toBeGreaterThan(15);
  expect([...hostColors.keys()].toSorted()).toEqual([...colorPairs.keys()].toSorted());
});

test("every size the host wires is a token the generated file defines", () => {
  expect(hostSizes.length).toBeGreaterThan(20);
  for (const { enumName, token } of hostSizes) {
    expect(sizeValues.has(`${enumName}.${token}`)).toBe(true);
  }
});

const schemes: Scheme[] = ["light", "dark"];
for (const scheme of schemes) {
  test(`the ${scheme} dev colours equal the generated basalt-ui tokens`, () => {
    const vars = devVars(scheme);
    for (const [token, variable] of hostColors) {
      const pair = colorPairs.get(token);
      expect({ token, value: vars[variable] }).toEqual({
        token,
        value: pair ? css(pair[scheme]) : undefined,
      });
    }
  });

  test(`the ${scheme} dev sizes equal the generated basalt-ui tokens`, () => {
    const vars = devVars(scheme);
    for (const { variable, enumName, token } of hostSizes) {
      expect({ variable, value: vars[variable] }).toEqual({
        variable,
        value: sizeValues.get(`${enumName}.${token}`),
      });
    }
  });
}
