import { describe, expect, test } from "bun:test";
import { parsePayload } from "./payload";

const theme = { scheme: "light" };

describe("parsePayload", () => {
  test("accepts a show artifact", () => {
    const payload = parsePayload({ artifact: { kind: "show", spec: { any: 1 } }, theme });
    expect(payload?.artifact).toEqual({ kind: "show", spec: { any: 1 } });
    expect(payload?.theme).toEqual({ scheme: "light" });
  });

  test("accepts docs with and without a title, and theme vars", () => {
    const md = parsePayload({
      artifact: { kind: "doc", format: "markdown", content: "# Hi" },
      theme: { scheme: "dark", vars: { "--iris-bg": "red" } },
    });
    expect(md?.artifact).toEqual({ kind: "doc", format: "markdown", content: "# Hi" });
    expect(md?.theme.vars).toEqual({ "--iris-bg": "red" });
    const titled = parsePayload({
      artifact: { kind: "doc", format: "markdown", title: "T", content: "x" },
      theme,
    });
    expect(titled?.artifact).toEqual({ kind: "doc", format: "markdown", title: "T", content: "x" });
  });

  test("takes the host's locale and clock, or falls back to English and its own clock", () => {
    const sent = parsePayload({
      artifact: { kind: "show", spec: {} },
      theme,
      locale: "de-DE",
      now: "2026-12-16T18:00:00Z",
    });
    expect(sent?.locale).toBe("de-DE");
    expect(sent?.now).toBe(Date.parse("2026-12-16T18:00:00Z"));
    const before = Date.now();
    const bare = parsePayload({ artifact: { kind: "show", spec: {} }, theme });
    expect(bare?.locale).toBe("en");
    expect(bare?.now).toBeGreaterThanOrEqual(before);
  });

  test("a well-formed locale the engine has no data for is kept, Intl falls back", () => {
    expect(
      parsePayload({ artifact: { kind: "show", spec: {} }, theme, locale: "tlh-Latn" })?.locale,
    ).toBe("tlh-Latn");
  });

  test.each([
    ["a non-string locale", { locale: 3 }],
    ["an empty locale", { locale: "" }],
    ["a malformed locale", { locale: "not a tag!" }],
    ["a non-string now", { now: 1_765_000_000_000 }],
    ["an unparsable now", { now: "yesterday" }],
  ])("rejects %s", (_name, extra) => {
    expect(parsePayload({ artifact: { kind: "show", spec: {} }, theme, ...extra })).toBeNull();
  });

  test.each([
    ["null", null],
    ["a string", "payload"],
    ["an array", []],
    ["no theme", { artifact: { kind: "show", spec: {} } }],
    ["a bad scheme", { artifact: { kind: "show", spec: {} }, theme: { scheme: "sepia" } }],
    [
      "non-string vars",
      { artifact: { kind: "show", spec: {} }, theme: { scheme: "dark", vars: { a: 1 } } },
    ],
    [
      "vars not an object",
      { artifact: { kind: "show", spec: {} }, theme: { scheme: "dark", vars: [] } },
    ],
    ["no artifact", { theme }],
    ["a show without spec", { artifact: { kind: "show" }, theme }],
    ["an unknown kind", { artifact: { kind: "video" }, theme }],
    ["a bad doc format", { artifact: { kind: "doc", format: "pdf", content: "x" }, theme }],
    ["a doc without content", { artifact: { kind: "doc", format: "markdown" }, theme }],
    [
      "an HTML doc (the host loads it itself)",
      { artifact: { kind: "doc", format: "html", content: "x" }, theme },
    ],
    [
      "a non-string title",
      { artifact: { kind: "doc", format: "markdown", title: 3, content: "x" }, theme },
    ],
  ])("rejects %s", (_name, value) => {
    expect(parsePayload(value)).toBeNull();
  });
});
