import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { devVars } from "./theme";

const read = (path: string) => readFileSync(join(import.meta.dir, path), "utf8");
const swift = read(
  "../../../apple/Packages/IrisUI/Sources/IrisUI/Components/Artifact/ArtifactTheme.swift",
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
