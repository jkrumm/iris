import { describe, expect, it } from "bun:test";
import * as fc from "fast-check";
import { extractFences } from "./fences.js";

const marker = fc.constantFrom("`", "~");
const otherMarker = (char: string) => (char === "`" ? "~" : "`");
const indent = fc.integer({ min: 0, max: 3 });
const openLength = fc.integer({ min: 3, max: 8 });
const lang = fc.stringMatching(/^[a-z][a-z0-9+-]{0,11}$/);
const info = fc.stringMatching(/^[a-z0-9][a-z0-9 ]{0,20}$/);
// A body line never opens or closes a fence, so the generated fence is the only one in the document.
const bodyLine = fc.string().filter((line) => !/[\r\n]/.test(line) && !/^ {0,3}[`~]/.test(line));
const body = fc.array(bodyLine, { maxLength: 6 });

describe("extractFences", () => {
  it("reads a generated fence back: marker, length, info string and body", async () => {
    await fc.assert(
      fc.property(
        marker,
        openLength,
        indent,
        indent,
        lang,
        info,
        body,
        fc.integer({ min: 0, max: 3 }),
        fc.constantFrom("", " ", "  "),
        (char, n, openIndent, closeIndent, language, rest, lines, extra, trailing) => {
          const opener = `${" ".repeat(openIndent)}${char.repeat(n)}${language} ${rest}`;
          const closer = `${" ".repeat(closeIndent)}${char.repeat(n + extra)}${trailing}`;
          const markdown = [opener, ...lines, closer].join("\n");
          expect(extractFences(markdown)).toEqual([
            { lang: language, info: rest.trim(), source: lines.join("\n") },
          ]);
        },
      ),
    );
  });

  it("keeps a fence open past a closing run shorter than its opener", async () => {
    await fc.assert(
      fc.property(
        marker,
        fc
          .integer({ min: 4, max: 8 })
          .chain((n) => fc.tuple(fc.constant(n), fc.integer({ min: 3, max: n - 1 }))),
        (char, [n, short]) => {
          const lines = [char.repeat(short), "still code"];
          const markdown = [char.repeat(n), ...lines].join("\n");
          expect(extractFences(markdown)).toEqual([
            { lang: "", info: "", source: lines.join("\n") },
          ]);
        },
      ),
    );
  });

  it("keeps a fence open past a closing run of the other marker", async () => {
    await fc.assert(
      fc.property(marker, openLength, fc.integer({ min: 3, max: 8 }), (char, n, m) => {
        const lines = [otherMarker(char).repeat(m), "still code"];
        const markdown = [char.repeat(n), ...lines].join("\n");
        expect(extractFences(markdown)).toEqual([{ lang: "", info: "", source: lines.join("\n") }]);
      }),
    );
  });

  it("closes only on a bare closing line: an info string after the run keeps the fence open", () => {
    expect(extractFences("```\ncode\n```js\nmore\n```")).toEqual([
      { lang: "", info: "", source: "code\n```js\nmore" },
    ]);
  });

  it("does not close on a closing line indented four spaces", () => {
    expect(extractFences("```\nx\n    ```\ny")).toEqual([
      { lang: "", info: "", source: "x\n    ```\ny" },
    ]);
  });

  it("closes on a closing line indented three spaces", () => {
    expect(extractFences("   ```ts\nx\n   ```")).toEqual([{ lang: "ts", info: "", source: "x" }]);
  });

  it("reads a tilde fence's backticks as text", () => {
    expect(extractFences("~~~\n```\n~~~")).toEqual([{ lang: "", info: "", source: "```" }]);
  });

  it("skips a backtick opener whose info string holds a backtick", () => {
    expect(extractFences("```a`b\nx\n```")).toEqual([{ lang: "", info: "", source: "" }]);
  });

  it("treats a shorter fence inside a longer one as text", () => {
    expect(extractFences("````md\n```ts\nx\n```\n````")).toEqual([
      { lang: "md", info: "", source: "```ts\nx\n```" },
    ]);
  });

  it("runs an unclosed fence to the end of the document", () => {
    expect(extractFences("```ts\na\nb")).toEqual([{ lang: "ts", info: "", source: "a\nb" }]);
  });

  it("returns every top-level fence in document order, with the first word lower-cased", () => {
    expect(extractFences("```TS\n1\n```\ntext\n~~~b c\n2\n~~~")).toEqual([
      { lang: "ts", info: "", source: "1" },
      { lang: "b", info: "c", source: "2" },
    ]);
  });

  it("reads CRLF line endings", () => {
    expect(extractFences("```ts\r\nx\r\n```")).toEqual([{ lang: "ts", info: "", source: "x" }]);
  });

  it("finds no fence in plain text", () => {
    expect(extractFences("No code here.\n``more``")).toEqual([]);
  });
});
